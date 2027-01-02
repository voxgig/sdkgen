# ProjectName SDK test feature

require 'digest'
require 'json'
require 'uri'
require_relative '../utility/struct/voxgig_struct'
require_relative 'base_feature'
require_relative '../utility/media'
require_relative '../utility/transfer'
require_relative '../utility/param'

class ProjectNameTestFeature < ProjectNameBaseFeature
  # The `body.<path>` form of an op's response transform: the mock rebuilds
  # whatever nesting the transform unwraps. Multi-segment on purpose: GraphQL
  # ops unwrap body.data.<field>, not just one level.
  ENVELOPE_RES_RE = /\A`body\.(.+)`\z/

  # The key a list's response transform
  # ["`$EACH`", "body", { "`$MERGE`" => "`.<key>`" }] reads each item's record under.
  ITEM_ENVELOPE_RE = /\A`\.([^.`$]+)`\z/

  # Where the links that the mock hands out point, and how long one lasts.
  LINK_ORIGIN = "https://files.test.invalid"
  LINK_LASTS = 3600000

  def self.item_envelope_key(restf)
    return nil unless restf.is_a?(Array) && 3 == restf.length &&
      '`$EACH`' == restf[0] && 'body' == restf[1] && restf[2].is_a?(Hash)
    merge = restf[2]['`$MERGE`']
    m = merge.is_a?(String) ? ITEM_ENVELOPE_RE.match(merge) : nil
    m.nil? ? nil : m[1]
  end

  def self.action_of(point)
    ProjectNameStruct.getpath(point, ["select", "$action"])
  end

  # The record the mock keeps: the request data without `$body`, which only the
  # wire carries, and `$action`. What the path names is the text it has there.
  def self.record(ctx)
    return ctx.reqdata unless ctx.reqdata.is_a?(Hash)
    named = (ProjectNameStruct.getpath(ctx.point, "args.params") || []).map { |param| param["name"] }
    sent = ctx.reqdata.slice(*named).transform_values { |val| ProjectNameUtilities.sent_form(val) }
    ProjectNameUtilities.plain(ctx.reqdata.except("$body", "$action").merge(sent), true)
  end

  # Merges what a call gives into a stored record. A list takes the stored one's
  # place, where struct's merge joins the two item by item.
  def self.take_over(held, given)
    clear_lists(held, given)
    ProjectNameStruct.merge([held, given])
  end

  def self.clear_lists(held, given)
    given.each do |key, val|
      had = held[key]
      if val.is_a?(Array) && had.is_a?(Array)
        held[key] = []
      elsif val.is_a?(Hash) && had.is_a?(Hash)
        clear_lists(had, val)
      end
    end
  end

  # The entity's declared identity field (`entity.id.field`), where it names
  # one other than the `id` every record already carries.
  def self.declared_id_field(config, entity_name)
    field = ProjectNameStruct.getpath(config, ["entity", entity_name, "id", "field"])
    field.is_a?(String) && !["", "id"].include?(field) ? field : nil
  end

  # The keys besides `id` a record is found by: declared field, then route
  # parameter.
  def self.own_id_fields(config, entity_name)
    [declared_id_field(config, entity_name), route_id_field(config, entity_name)].compact.uniq - ["id"]
  end

  # The names of a route's path parameters, in order.
  def self.path_params(point)
    parts = ProjectNameStruct.getprop(point, "parts")
    (parts.is_a?(Array) ? parts : []).map { |part| part.to_s[/\A\{([^{}\/]+)\}\z/, 1] }.compact
  end

  # The parameter the entity's own route ends in, else the one query parameter
  # it requires. A route that ends in a literal gives its last parameter, where
  # no operation has a better answer.
  def self.route_id_field(config, entity_name)
    fallback = nil
    ["load", "remove", "update", "patch"].each do |opname|
      points = ProjectNameStruct.getpath(config, ["entity", entity_name, "op", opname, "points"])
      next unless points.is_a?(Array)
      canonical = points.select { |pt| ProjectNameStruct.getpath(pt, ["select", "$action"]).nil? }
      terminal = ->(pt) { (pt["parts"] || []).last.to_s.start_with?("{") }
      best = (canonical.empty? ? points : canonical).each_with_index
        .min_by { |pt, i| [terminal.call(pt) ? 0 : 1, (pt["parts"] || []).length, i] }&.first
      next if best.nil?
      names = path_params(best)
      return names.last if terminal.call(best) && !names.empty?
      query = ProjectNameStruct.getpath(best, ["args", "query"])
      reqd = (query.is_a?(Array) ? query : []).select { |arg| true == arg["reqd"] }
      return reqd[0]["name"].to_s if 1 == reqd.length
      fallback ||= names.last
    end
    fallback || "id"
  end

  # What the far end of an upload in parts reads: each file by its slot's key, each
  # entity's records, and the parts of an upload.
  attr_reader :bytes, :records, :uploads

  def self.mint_id
    "%04x%04x%04x%04x" % [rand(0x10000), rand(0x10000), rand(0x10000), rand(0x10000)]
  end

  def initialize
    super
    @version = "0.0.1"
    @name = "test"
    @active = true
    @client = nil
    @options = nil
    # Requests at once share the records and the call count, under this lock.
    @mock_lock = Mutex.new
    @bytes = {}
    # By URL. Nil where the session was ended.
    @uploads = {}
    @secret = ProjectNameTestFeature.mint_id
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options
    own = options.is_a?(Hash) ? options : {}
    @bytes = {}
    @uploads = {}
    seed_slots(own["binary"])

    entity = ProjectNameUtilities.plain(own["entity"], true)
    entity = {} unless entity.is_a?(Hash)
    @records = entity

    @client.mode = "test"

    # Ensure entity ids are correct.
    ProjectNameStruct.walk(entity, ->(key, val, _parent, path) {
      if path.length == 2 && val.is_a?(Hash) && key
        val["id"] = key
        declared = ProjectNameTestFeature.declared_id_field(ctx.config, path[0])
        ProjectNameTestFeature.own_id_fields(ctx.config, path[0]).each do |id_field|
          # A seed that says what its route's parameter holds keeps it.
          val[id_field] = key if id_field == declared || val[id_field].nil?
        end
      end
      val
    })

    test_self = self

    # Answers nil where it needs the request's body and was not given it.
    answer = ->(fctx, url, _fetchdef, data) {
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

      respond = ->(status, data, extra = nil) {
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

      if url.start_with?(LINK_ORIGIN) || (ProjectNameUtilities.transfer_of(fctx, _fetchdef) || {})["leg"] == true
        return test_self.link_answer(fctx, url, _fetchdef, data)
      end

      far = test_self.parts_far(fctx)
      told = far&.fetch("answer")&.call(test_self, fctx, _fetchdef, respond, data)
      return told == :body ? nil : told unless told.nil?

      # What an operation answers, with the links that its point hands out.
      handing = ->(out) {
        links = fctx.point.is_a?(Hash) ? fctx.point["links"] : nil
        respond.call(200, out, links.nil? || links.empty? ? nil : { "headers" => test_self.linked(fctx, out) })
      }

      op = fctx.op
      # A record created for an entity nothing seeded is kept for the next call.
      entmap = ProjectNameStruct.getprop(entity, op.entity)
      unless entmap.is_a?(Hash)
        entmap = {}
        entity[op.entity] = entmap
      end

      slotkind = ProjectNameTestFeature.slot_kind(fctx.config, op.entity, fctx.point, op.name)
      if slotkind == "read" || slotkind == "write"
        return test_self.slot_answer(fctx, op, entmap, _fetchdef, slotkind, respond, data)
      end

      if op.name == "load"
        found = test_self.matching(fctx, op, entmap, fctx.reqmatch)
        ent = ProjectNameStruct.getelem(found, 0)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        ProjectNameStruct.delprop(ent, "$KEY")
        handing.call(ProjectNameStruct.clone(ent))

      elsif op.name == "list"
        found = test_self.matching(fctx, op, entmap, fctx.reqmatch)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless found
        if found.is_a?(Array)
          found.each { |item| ProjectNameStruct.delprop(item, "$KEY") }
        end
        handing.call(ProjectNameStruct.clone(found))

      elsif op.name == "update" || op.name == "patch"
        found = test_self.matching(fctx, op, entmap, ProjectNameTestFeature.record(fctx))
        ent = ProjectNameStruct.getelem(found, 0)
        # update miss: 404, never another record
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        return nil if slotkind == "parts" && data.nil?
        if ent.is_a?(Hash) && fctx.reqdata.is_a?(Hash)
          ProjectNameTestFeature.take_over(ent, ProjectNameTestFeature.record(fctx))
        end
        ProjectNameStruct.delprop(ent, "$KEY")
        out = ProjectNameStruct.clone(ent)
        test_self.parts_answer(fctx, op.entity, ProjectNameStruct.getprop(ent, "id"), _fetchdef, data) if slotkind == "parts"
        handing.call(out)

      elsif op.name == "remove"
        found = test_self.matching(fctx, op, entmap, fctx.reqmatch)
        ent = ProjectNameStruct.getelem(found, 0)
        # Remove only the first matched entity. If nothing matches,
        # succeed as a no-op rather than erroring. An action has an endpoint
        # of its own, which leaves the record.
        if ent.is_a?(Hash) && ProjectNameTestFeature.action_of(fctx.point).nil?
          id = ProjectNameStruct.getprop(ent, "id")
          ProjectNameStruct.delprop(entmap, id)
        end
        respond.call(200, nil, nil)

      elsif op.name == "create"
        return nil if slotkind == "parts" && data.nil?
        test_self.build_args(fctx, op, fctx.reqdata)
        id = ProjectNameUtilities.sent_form(ProjectNameUtilities.param_value(fctx, fctx.point, "id"))
        id ||= ProjectNameTestFeature.mint_id

        ent = ProjectNameStruct.clone(ProjectNameTestFeature.record(fctx))
        if ent.is_a?(Hash)
          held = ProjectNameTestFeature.action_of(fctx.point) && ProjectNameStruct.getprop(entmap, id)
          ent = ProjectNameTestFeature.take_over(held, ent) if held.is_a?(Hash)
          ent["id"] = id
          ProjectNameTestFeature.own_id_fields(fctx.config, op.entity).each do |id_field|
            ent[id_field] = id if ent[id_field].nil?
          end
          far&.fetch("opened")&.call(test_self, fctx, ent)
          ProjectNameStruct.setprop(entmap, id, ent)
          ProjectNameStruct.delprop(ent, "$KEY")
          out = ProjectNameStruct.clone(ent)
          test_self.parts_answer(fctx, op.entity, id, _fetchdef, data) if slotkind == "parts"
          return handing.call(out)
        end
        respond.call(200, ent, nil)

      else
        respond.call(404, nil, { "statusText" => "Unknown operation" })
      end
    }

    test_fetcher = ->(fctx, fullurl, fetchdef) {
      out = @mock_lock.synchronize { answer.call(fctx, fullurl.to_s, fetchdef, nil) }
      next out unless out.nil?
      # A body is read only for a record that is there, and outside the lock,
      # as its source can make a request of its own; the answer then looks the
      # record up again.
      data = ProjectNameTestFeature.body_bytes(fetchdef.is_a?(Hash) ? fetchdef["body"] : nil)
      @mock_lock.synchronize { answer.call(fctx, fullurl.to_s, fetchdef, data) }
    }

    # Optional network behaviour simulation over the mock transport. Enable
    # per test via `SDK.test({ "net" => { "latency" => ..., ... } })`. When
    # "net" is absent the mock behaves exactly as before (no wrapping), so
    # existing generated tests are unaffected.
    net = own["net"]
    net = nil unless net.is_a?(Hash)
    ctx.utility.fetcher = net.nil? ? test_fetcher : make_netsim(net, test_fetcher)
  end

  SLOT_CHUNK = 65536
  OCTET = "application/octet-stream"

  # What a point moves: bytes out of a slot, bytes into one, or a multipart
  # body whose binary fields each fill a slot. An unnamed raw binary body is a
  # slot's only where the entity also reads an unnamed slot; elsewhere it is
  # the operation's own body, and the operation answers as any other.
  def self.slot_kind(config, entity, point, opname)
    return nil unless point.is_a?(Hash)
    writes = ["create", "update", "patch"].include?(opname)
    res = point["response"].is_a?(Hash) ? point["response"] : {}
    body = point["body"].is_a?(Hash) ? point["body"] : {}
    return "read" if opname == "load" && res["kind"] == "raw" && res["binary"] == true
    if writes && body["kind"] == "raw" && body["binary"] == true
      named = point["select"].is_a?(Hash) && !point["select"]["$action"].to_s.empty?
      return named || unnamed_read?(config, entity) ? "write" : nil
    end
    if writes && body["kind"] == "multipart" && (body["fields"] || []).any? { |f| f.is_a?(Hash) && f["binary"] == true }
      return "parts"
    end
    nil
  end

  def self.unnamed_read?(config, entity)
    points = ProjectNameStruct.getpath(config, ["entity", entity, "op", "load", "points"])
    (points.is_a?(Array) ? points : []).any? do |p|
      p.is_a?(Hash) && p["active"] != false && (p["select"] || {})["$action"].to_s.empty? &&
        (p["response"] || {})["kind"] == "raw" && (p["response"] || {})["binary"] == true
    end
  end

  def self.seed_bytes(value)
    return value.b if value.is_a?(String) && value.encoding == Encoding::BINARY
    return value.dup.force_encoding(Encoding::UTF_8).b if value.is_a?(String)
    return value.pack("C*") if value.is_a?(Array)
    "".b
  end

  # Slots described, never their bytes: `{ entity => { id => { slot => { size, type, etag } } } }`.
  # A file at a URL that a caller gave is in none.
  def slots
    out = {}
    @mock_lock.synchronize do
      @bytes.each do |key, stored|
        next unless key.is_a?(Array)
        entity, id, slot = key
        tagged(stored)
        ((out[entity] ||= {})[id] ||= {})[slot] = describe_slot(stored)
      end
    end
    out
  end

  def slot_key(entity, id, slot)
    [entity.to_s, id.to_s, slot.to_s]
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
          # A seed that names no type is served as the operation declares.
          stored["untyped"] = true unless plain && seed["type"].is_a?(String)
          @bytes[slot_key(entity, id, slot == "$body" ? "" : slot)] = stored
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
        (if_none == "*" || etag_list(if_none).any? { |t| t.delete_prefix("W/") == stored["etag"].delete_prefix("W/") })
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

  def self.text_answer(status, status_text, text)
    bytes_answer(status, status_text, { "content-type" => "text/plain" }, text.b)
  end

  # Without a body, which the faults of a simulated network would take for a file's.
  def self.json_answer(status, headers, json)
    typed = json.nil? ? {} : { "content-type" => "application/json" }
    return { "status" => status, "statusText" => "", "headers" => typed.merge(headers), "json" => -> { json } }, nil
  end

  # When a link ends, as an answer states it there: how many seconds are left
  # where the name says so, else a time, as a number where the field holds one.
  def self.end_stated(path, type, at)
    return ((at - now_ms) / 1000.0).ceil if path.match?(/(?:in|seconds|ttl)\z/i)
    return at / 1000 if type.to_s.match?(/NUMBER|INTEGER/)
    Time.at(0, at, :millisecond).utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ")
  end

  def self.now_ms
    Process.clock_gettime(Process::CLOCK_REALTIME, :millisecond)
  end

  def explain_slot(ctx, stored)
    return unless ctx.ctrl.explain.is_a?(Hash)
    test = ctx.ctrl.explain["test"].is_a?(Hash) ? ctx.ctrl.explain["test"] : {}
    ctx.ctrl.explain["test"] = test.merge("slot" => describe_slot(stored))
  end

  # The record a slot point names by its path parameters. A point with none
  # names the entity's one record: the first by key, where more are held.
  def slot_record(ctx, op, entmap)
    names = ProjectNameTestFeature.path_params(ctx.point)
    if names.empty?
      first = ProjectNameStruct.keysof(entmap).first
      ent = first.nil? ? nil : ProjectNameStruct.getprop(entmap, first)
    else
      args = names.to_h { |name| [name, ProjectNameUtilities.param_value(ctx, ctx.point, name)] }
      ent = ProjectNameStruct.getelem(matching(ctx, op, entmap, args), 0)
    end
    ProjectNameStruct.delprop(ent, "$KEY") if ent.is_a?(Hash)
    ent
  end

  def slot_answer(ctx, op, entmap, fetchdef, way, respond, data)
    ent = slot_record(ctx, op, entmap)
    return respond.call(404, nil, { "statusText" => "Not found" }) unless ent.is_a?(Hash)
    slot = (ProjectNameStruct.getpath(ctx.point, "select.$action") || "").to_s
    key = slot_key(op.entity, ProjectNameStruct.getprop(ent, "id"), slot)
    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : {}
    stored = @bytes[key]
    tagged(stored) unless stored.nil?

    if way == "write"
      return nil if data.nil?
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
      return respond.call(200, ProjectNameStruct.clone(ent), { "headers" => { "etag" => stored["etag"] } })
    end

    return respond.call(404, nil, { "statusText" => "Not found" }) if stored.nil?
    read_answer(ctx, stored, headers, ProjectNameStruct.getpath(ctx.point, "response.media"))
  end

  # A stored slot, whole or a range of it, as the request's conditions ask.
  def read_answer(ctx, stored, headers, media = nil)
    explain_slot(ctx, stored)

    size = stored["data"].bytesize
    type = stored["untyped"] == true && media.is_a?(String) ? media : stored["type"]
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
        "content-type" => type, "content-length" => (last - first + 1).to_s,
        "content-range" => "bytes #{first}-#{last}/#{size}"), stored["data"].byteslice(first, last - first + 1))
    end
    ProjectNameTestFeature.bytes_answer(200, "OK", tags.merge("content-type" => type,
      "content-length" => size.to_s), stored["data"])
  end

  # A harness can drive the mock with a client of its own.
  def binary_of(ctx)
    ctx.client._binary if ctx.client.respond_to?(:_binary)
  end

  # The far end of uploads in parts, where this SDK has their plugin.
  def parts_far(ctx)
    plugin = binary_of(ctx)&.plugins&.fetch("session-parts", nil)
    plugin.nil? ? nil : plugin["far"]
  end

  # Puts a link into the record, or its headers, for each slot the point names,
  # and with one to write by what its form and its completion take. An action's
  # is always new. Any other record keeps the one it states, and has none for
  # a slot that holds nothing to read.
  def linked(ctx, answer)
    headers = {}
    held = ->(record, path) { ProjectNameStruct.getpath(record, path) }
    [answer].flatten(1).select { |record| record.is_a?(Hash) }.each do |record|
      ctx.point["links"].each do |fact|
        session, dir = fact.values_at("session", "dir")
        key = slot_key(ctx.op.entity, record["id"], fact["slot"])
        next if !session.nil? && (dir != "write" || binary_of(ctx)&._spoken(session).nil?)
        next if ProjectNameTestFeature.action_of(ctx.point).nil? &&
          (!held.call(record, fact["url"]).nil? || (dir == "read" && !@bytes.key?(key)))
        at = ProjectNameTestFeature.now_ms + LINK_LASTS
        put = lambda do |path, value|
          next headers[path[7..].downcase] = value.to_s if path.start_with?("header:")
          ProjectNameStruct.setpath(record, path, value)
        end
        put.call(fact["url"], minted(key, session || dir, at, session.nil? ? "" : ProjectNameTestFeature.mint_id))
        unless fact["expires"].nil?
          fields = ProjectNameStruct.getpath(ctx.config, ["entity", ctx.op.entity, "fields"]) || []
          type = fields.find { |field| fact["expires"] == field["name"] }&.fetch("type", nil)
          put.call(fact["expires"], ProjectNameTestFeature.end_stated(fact["expires"], type, at))
        end
        put.call(fact["fields"], { "key" => ProjectNameTestFeature.mint_id }) unless fact["fields"].nil?
        ((fact["complete"] || {})["fields"] || {}).each_value do |path|
          put.call(path, ProjectNameTestFeature.mint_id) if held.call(record, path).nil?
        end
      end
    end
    headers
  end

  # The link to a slot, for a direction or a kind of upload session, until a
  # time: signed, as storage signs one. Each session has a name of its own.
  def minted(key, use, at, upload)
    path = "/" + key.map { |part| ProjectNameStruct.escurl(part) }.join("/")
    sum = Digest::SHA256.hexdigest([@secret, use, path, at, upload].join(" "))
    "#{LINK_ORIGIN}#{path}?#{upload.empty? ? "" : "upload=#{upload}&"}expires=#{at}&signature=#{sum[0, 32]}"
  end

  # The key of the slot that a link of the mock's names, when it ends, and the
  # upload session that it is of.
  def self.minted_for(url)
    at = URI.parse(url)
    query = URI.decode_www_form(at.query.to_s).to_h
    [at.path[1..].to_s.split("/", -1).map { |part| URI.decode_www_form_component(part) },
     query["expires"].to_i, query["upload"].to_s]
  end

  # What storage beside the API answers at a link: a minted one for the slot
  # it was signed for, one that an answer held for the slot of its call, and
  # one that the caller gave for what was put there.
  def link_answer(ctx, url, fetchdef, data)
    fact, size = (ProjectNameUtilities.transfer_of(ctx, fetchdef) || {}).values_at("link", "size")
    fact ||= {}
    return session_answer(ctx, url, fetchdef, fact["session"], size, data) unless fact["session"].nil?
    writes = ![nil, "GET"].include?(fetchdef["method"])
    key = url
    unless ctx.entity.nil?
      record = ctx.result&.resdata || ctx.entity.instance_variable_get(:@_data)
      key = slot_key(ctx.op.entity, record.is_a?(Hash) ? record["id"] : nil, fact["slot"])
    end
    if url.start_with?(LINK_ORIGIN)
      key, ends, = ProjectNameTestFeature.minted_for(url)
      if url != minted(key, writes ? "write" : "read", ends, "")
        return ProjectNameTestFeature.text_answer(403, "Forbidden", "The signature does not match.")
      end
      if ends <= ProjectNameTestFeature.now_ms
        return ProjectNameTestFeature.text_answer(403, "Forbidden", "The link has expired.")
      end
    end
    return link_takes(ctx, key, (fact["send"] || {})["file"], fetchdef, data) if writes
    stored = @bytes[key]
    return ProjectNameTestFeature.text_answer(404, "Not found", "The link names no file.") if stored.nil?
    read_answer(ctx, tagged(stored), fetchdef["headers"], fact["media"])
  end

  # What the far end of an upload session answers, at a URL that the mock handed
  # out for one: the plugin of its dialect reads the request and words the answer.
  # The slot gets its file once the whole size is here.
  def session_answer(ctx, url, fetchdef, dialect, size, data)
    spoken = binary_of(ctx)._spoken(dialect)
    key, ends, named = ProjectNameTestFeature.minted_for(url)
    upload = @uploads.key?(url) ? @uploads[url] : { "chunks" => [], "held" => 0 }
    if upload.nil? || named.empty? || ends <= ProjectNameTestFeature.now_ms || url != minted(key, dialect, ends, named)
      return ProjectNameTestFeature.text_answer(404, "Not found", "The URL names no upload session.")
    end

    asked = spoken["far"]["asked"].call(fetchdef["method"].to_s, fetchdef["headers"])
    append = asked["phase"] == "append"
    if append && !upload["complete"]
      return nil if data.nil?
      if asked["offset"] != upload["held"]
        return ProjectNameTestFeature.text_answer(409, "Conflict", "The session holds #{upload["held"]} bytes.")
      end
      upload["chunks"] << data
      upload["held"] += data.bytesize
    end
    @uploads[url] = asked["phase"] == "abandon" ? nil : upload
    if !upload["complete"] && size == upload["held"] && (append || !spoken["signals"])
      @bytes[key] = tagged({ "data" => upload["chunks"].join.b, "type" => OCTET, "untyped" => true })
      upload.merge!("complete" => true, "chunks" => [])
    end

    said = spoken["far"]["answer"].call({
      "phase" => asked["phase"], "offset" => upload["held"], "size" => size, "complete" => upload["complete"] == true,
      "expires" => ProjectNameTestFeature.end_stated("", nil, ends),
      "record" => ProjectNameStruct.clone((@records[key[0]] || {})[key[1]]),
    })
    ProjectNameTestFeature.json_answer(said["status"], said["headers"] || {}, said["json"])
  end

  # The parts of a multipart body: name, the declared content type, the bytes.
  def self.multipart_parts(data, type)
    boundary = type[/boundary=(?:"([^"]+)"|([^;\s]+))/i, 1] || type[/boundary=(?:"([^"]+)"|([^;\s]+))/i, 2]
    return nil if boundary.nil?
    parts = []
    data.split("--#{boundary}".b)[1..].to_a.each do |chunk|
      break if chunk.start_with?("--")
      head, part = chunk.byteslice(2..).split("\r\n\r\n".b, 2)
      next if part.nil?
      parts << {
        "name" => head[/content-disposition:[^\r\n]*;\s*name="([^"]*)"/i, 1],
        "type" => head[/^content-type:\s*([^\r\n]*)$/i, 1].to_s, "data" => part.byteslice(0, part.bytesize - 2),
      }
    end
    parts
  end

  # The file that a write carries: its body, or that part of a form.
  def file_sent(headers, field, data)
    type = ProjectNameTestFeature.header(headers, "content-type")
    return { "data" => data, "type" => type } unless type.match?(%r{\Amultipart/form-data}i)
    (ProjectNameTestFeature.multipart_parts(data, type) || []).find { |part| (field || "file") == part["name"] }
  end

  # Keeps the file that a write at a link carries, or the part of one.
  def link_takes(ctx, key, field, fetchdef, data)
    return nil if data.nil?
    file = file_sent(fetchdef["headers"], field, data)
    return ProjectNameTestFeature.text_answer(400, "Bad Request", "The form holds no file.") if file.nil?
    stored = tagged({ "data" => file["data"], "type" => file["type"].empty? ? OCTET : file["type"] })
    headers = parts_far(ctx)&.fetch("takes")&.call(self, ctx, stored)
    @bytes[key] = stored if headers.nil?
    ProjectNameTestFeature.bytes_answer(200, "OK", { "etag" => stored["etag"] }.merge(headers || {}))
  end

  # A multipart write fills a slot per binary field, named for the field; a
  # list field keeps its last part.
  def parts_answer(ctx, entity, id, fetchdef, data)
    fields = ProjectNameStruct.getpath(ctx.point, "body.fields")
    binary = (fields.is_a?(Array) ? fields : []).select { |f| f.is_a?(Hash) && f["binary"] == true }.map { |f| f["name"] }
    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : {}
    type = ProjectNameTestFeature.header(headers, "content-type")
    (ProjectNameTestFeature.multipart_parts(data, type) || []).each do |part|
      next unless binary.include?(part["name"])
      @bytes[slot_key(entity, id, part["name"])] = {
        "data" => part["data"], "type" => part["type"].empty? ? OCTET : part["type"],
      }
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

    do_sleep = ->(ms, fetchdef) { _wait(ms, net["sleep"], fetchdef) }
    faults = ProjectNameUtilities.body_faults(net["body"], ->(ms) { _wait(ms, net["sleep"], nil) })

    ->(fctx, fullurl, fetchdef) {
      call = @mock_lock.synchronize { @netcalls += 1 }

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
      res, err = inner.call(fctx, fullurl, fetchdef)
      [faults.call(fctx, res, fetchdef), err]
    }
  end

  # The entity's own endpoint: a terminal `{param}` marks a record route,
  # and among equals the shallower path wins (the same rule as make_point).
  def pick_point(points)
    return nil unless points.is_a?(Array) && !points.empty?
    plain = points.select { |p| ProjectNameTestFeature.action_of(p).nil? }
    points = plain unless plain.empty?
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

  # The stored records a call means. The route it took may ask for more than the
  # one build_args reads, or take it from the entity. Most seeds name no parent,
  # so that rules out only a record that holds another value.
  def matching(ctx, op, entmap, args)
    point = ctx.point
    found = ProjectNameStruct.select(entmap, build_args(ctx, op, args))
    return found if point.nil? || !ProjectNameStruct.getpath(point, "select.$action").nil?

    needs = {}
    %w[params query].each do |kind|
      (ProjectNameStruct.getpath(point, "args.#{kind}") || []).each do |arg|
        name = ProjectNameStruct.getprop(arg, "name")
        val = if "query" == kind
                ProjectNameStruct.getprop(args, name)
              else
                ProjectNameUtilities.param_value(ctx, point, name)
              end
        next if true != ProjectNameStruct.getprop(arg, "reqd") || "id" == name || val.nil?
        needs[name] = ProjectNameUtilities.wire_text(val)
      end
    end

    idfrom = ProjectNameStruct.getpath(ctx.config, "entity.#{op.entity}.id.from")
    found.select do |ent|
      needs.all? do |name, val|
        from = ProjectNameStruct.getprop(idfrom, name)
        held = [ProjectNameStruct.getprop(ent, name)]
        held << ProjectNameStruct.getpath(ent, from) if from.is_a?(String)
        held = held.reject { |one| one.nil? || ProjectNameStruct.isnode(one) }
        held.empty? || held.any? { |one| val == ProjectNameUtilities.wire_text(one) }
      end
    end
  end

  # An id is compared as text: the call or the record may hold it as a number.
  def self.id_forms(val)
    val = ProjectNameUtilities.sent_form(val)
    text = ProjectNameUtilities.wire_text(val)
    return [{ "`$LIKE`" => "^#{text}$" }] if /\A[0-9]+\z/.match?(text)
    val.is_a?(Numeric) ? [val, text] : [val]
  end

  def build_args(ctx, op, args)
    opname = op.name
    points = ProjectNameStruct.getpath(ctx.config, "entity.#{ctx.entity.get_name}.op.#{opname}.points")
    point = pick_point(points)

    # Path AND query: a path-only read misses a query-addressed record
    # (e.g. GET /result?trace_id=), which has no path param at all.
    # select marks each child it reads, and the point is the shared config's.
    params_path = ProjectNameStruct.clone(ProjectNameStruct.getpath(point, "args.params"))
    reqd_params = ProjectNameStruct.select(params_path, { "reqd" => true })
    query_path = ProjectNameStruct.clone(ProjectNameStruct.getpath(point, "args.query"))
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
      if key == "id" || reqd.include?(key)
        v = ProjectNameUtilities.param_value(ctx, ctx.point, key)
        ka = op.alias_map ? ProjectNameStruct.getprop(op.alias_map, key) : nil

        kf = idfrom[key]

        qor = []
        ProjectNameTestFeature.id_forms(v).each do |form|
          qor << { key => form }
          qor << { ka => form } if ka.is_a?(String)

          # An alternative, never a replacement: a seed keeping the parameter
          # flat is still found.
          qor << kf.split(".").reverse.reduce(form) { |acc, k| { k => acc } } if kf.is_a?(String) && kf != key
        end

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
