# ProjectName SDK binary feature: session-parts plugin
#
# Upload sessions in parts: the API's operations open an upload, take a part
# each, and complete the file.
require "json"
require_relative "../../../../core/control"
require_relative "../../../../utility/binary"
require_relative "../../../../utility/media"
require_relative "../../../../utility/option"
require_relative "../../../../utility/param"
require_relative "../../../../utility/transfer"
require_relative "../../binary_session"
require_relative "parts_far"

# The operations of an upload, and the values that they take from its entity.
module ProjectNameBinaryParts
  S = ProjectNameBinarySession
  U = ProjectNameUtilities

  # The answers after which the same request can succeed, beside a 5xx and none.
  PASSING = [408, 425, 429].freeze
  HASHES = %w[md5 sha1 sha256 sha512].freeze
  # The values that the model names in braces. One alone is sent as the number it is.
  BRACES = /\{(\w+)(:hex)?\}/.freeze
  LONE = /\A\{(number|offset|size)\}\z/.freeze
  ARGUMENTS = %w[params query header cookie].freeze

  def self.held(entity, part)
    entity.instance_variable_get(part)
  end

  def self.scalar?(value)
    !value.nil? && S.scalar?(value)
  end

  def self.present(entries)
    entries.to_h.select { |_name, value| scalar?(value) }
  end

  def self.counted(value)
    value = value.to_i if (value.is_a?(String) && value.match?(/\A\d+\z/)) ||
      (value.is_a?(Float) && value.finite? && value == value.floor)
    S.whole?(value) ? value : nil
  end

  def self.model(entity, name = entity.get_name)
    entity.get_client.get_root_ctx.config.dig("entity", name) || {}
  end

  def self.session_of(entity)
    model(entity)["session"]
  end

  def self.points_of(entity, op)
    (model(entity, op["entity"] || entity.get_name).dig("op", op["op"], "points") || [])
      .select { |point| op["action"].to_s == point.dig("select", "$action").to_s }
  end

  # The arguments of an operation's endpoints.
  def self.args_of(entity, op)
    points_of(entity, op).flat_map { |point| ARGUMENTS.flat_map { |kind| (point["args"] || {})[kind] || [] } }
  end

  # The operations of an upload, and the plain load of its entity with what that requires.
  def self.operations(entity)
    load = { "op" => "load" }
    load["args"] = args_of(entity, load).select { |arg| arg["reqd"] == true }.map { |arg| arg["name"] }
    session_of(entity).values_at("part", "complete", "abort", "held").compact << load
  end

  # The paths of the values that operations take from the session's record.
  def self.record_paths(ops)
    ops.flat_map { |op| (op["fields"] || {}).values }.reject { |path| braced?(path) }
  end

  # An entity's key: its name in a match, and its field in a record.
  def self.key_of(entity)
    name, field = (model(entity)["id"] || {}).values_at("name", "field").map { |one| one.to_s.empty? ? nil : one }
    [name || "id", field || name || "id"]
  end

  # The key of the record that an entity stands for, which its match names first.
  def self.record_key(entity)
    name, field = key_of(entity)
    [(held(entity, :@_match) || {})[name], (held(entity, :@_data) || {})[field]].find { |key| scalar?(key) }
  end

  # The record that an entity holds, unless its match names another.
  def self.record_of(entity)
    data = held(entity, :@_data) || {}
    key = data[key_of(entity)[1]]
    !scalar?(key) || key.to_s == record_key(entity).to_s ? data : nil
  end

  # The value at a path of the session's record, from the entity or else from what a load
  # told. A token holds each under the whole of its path.
  def self.record_value(entity, path, told = nil)
    key = path == key_of(entity)[1] ? record_key(entity) : nil
    return key unless key.nil?
    [record_of(entity), told].compact.each do |from|
      value = from[path].nil? ? S.value_at(path, from, nil) : from[path]
      return value unless value.nil?
    end
    nil
  end

  # The size of each part that the API fixes, by a number or in the session's record.
  def self.fixed_part(entity, told = nil)
    part = (session_of(entity)["size"] || {})["part"]
    size = counted(part.is_a?(String) ? record_value(entity, part, told) : part)
    S.whole?(size, 1) ? size : nil
  end

  # The size of the parts that an upload has begun with, which the rest of it keeps.
  def self.begun(state)
    state["resumed"] == true || 0 < (state["offset"] || 0) ? state["part"] : nil
  end

  # Whether a call must give an argument, for each endpoint that takes one of that name.
  def self.args_named(entity, op, name)
    args_of(entity, op).select { |arg| name == arg["name"] }.map { |arg| arg["reqd"] == true }
  end

  # What the caller gave for an argument that the session leaves open. One that the
  # operation requires can also stand in the record, or in what opened the upload.
  def self.arg_of(entity, state, op, name)
    return record_key(entity) if name == key_of(entity)[0]
    given = [held(entity, :@_match), state["given"]].map { |from| (from || {})[name] }.find { |value| !value.nil? }
    required = args_named(entity, op, name)
    return given if !given.nil? || !(required.empty? || required.include?(true))
    [record_of(entity), state["sent"]].map { |from| (from || {})[name] }.find { |value| !value.nil? }
  end

  def self.braced?(text)
    BRACES.match?(text.to_s)
  end

  def self.hashes_in(texts)
    names = texts.flat_map { |text| text.to_s.scan(BRACES).map(&:first) }
    HASHES & names
  end

  def self.texts_of(item)
    item.is_a?(String) ? [item] : (item || {}).values
  end

  def self.filled(text, values)
    lone = text[LONE, 1]
    return values[lone] unless lone.nil?
    text.gsub(BRACES) do
      name, hex = $1, $2
      HASHES.include?(name) ? values["sums"][name].digest(!hex.nil?) : values[name].to_s
    end
  end

  # Whether another request can be answered otherwise: none answered this one, or
  # its answer says so.
  def self.passing?(err)
    status = S.status_of(err)
    code = err.respond_to?(:code) ? err.code.to_s : ""
    PASSING.include?(status) || 500 <= status || (status < 300 && !S::REFUSAL.match?(code))
  end

  # A value as it is compared: an entity tag without its quotes or its mark as weak.
  def self.plain(value)
    return JSON.generate(value) if value.is_a?(Hash) || value.is_a?(Array)
    U.scalar_text(value).delete_prefix("W/").sub(/\A"(.*)"\z/, '\1')
  end

  def self.values_in(record)
    (record || {}).values.flat_map { |value| value.is_a?(Hash) ? [plain(value), *values_in(value)] : [plain(value)] }
  end

  # Whether a record of the API's own list is of the part that an entry names.
  def self.lists?(record, entry)
    values = values_in(record)
    return values.include?(plain(entry)) unless entry.is_a?(Hash)
    entry.compact.all? do |name, value|
      known = (record || {})[name]
      known.nil? ? values.include?(plain(value)) : plain(known) == plain(value)
    end
  end

  # A record without its link, which is a secret that no receipt holds.
  def self.unlinked(entity, op, record)
    out = ProjectNameStruct.clone(record)
    points = model(entity, op["entity"] || entity.get_name).dig("op", op["op"], "points") || []
    points.flat_map { |point| point["links"] || [] }.each do |fact|
      url, expires, method, headers, fields, digest = fact.values_at("url", "expires", "method", "headers", "fields", "digest")
      [url, expires, method, *texts_of(headers), fields, digest].compact.each do |path|
        *names, last = path.split(".")
        at = names.reduce(out) { |from, name| from.is_a?(Hash) ? from[name] : nil }
        at.delete(last) if at.is_a?(Hash)
      end
    end
    out
  end

  # An upload begins with a create, or goes on with the record that a load finds, and
  # its other operations take what either was given, but for the key of that call.
  def self.found(ctx, state)
    entity = ctx.entity
    op = ctx.op&.name
    return state if !%w[create load].include?(op) || !(ctx.point || {}).dig("select", "$action").nil?
    name, field = key_of(entity)
    key = ctx.result.resdata.is_a?(Hash) ? ctx.result.resdata[field] : nil
    of = scalar?(key) ? key.to_s : nil
    args = %w[query header cookie].flat_map { |kind| U.call_args(ctx, kind) }
    own = S.key_header(ctx).downcase
    keys = args.select { |_arg, wire| own == wire.downcase }.map(&:first)
    given = present([*(ctx.spec&.params || {}).to_a, *args.map { |arg, _wire, value| [arg, value] }]
      .reject { |arg, _value| keys.include?(arg) })
    if op == "create"
      # A match from before this create would name another record.
      match = held(entity, :@_match) || {}
      entity.instance_variable_set(:@_match, match.merge(name => key)) unless of.nil? || match[name].nil?
      names = operations(entity).flat_map { |one| one["args"] || [] } - keys
      return { "of" => of, "given" => given, "sent" => names.to_h { |one| [one, (ctx.reqdata || {})[one]] }.compact }
    end
    return { "of" => of, "given" => given } if !of.nil? && !state["of"].nil? && of != state["of"]
    state.merge!("of" => state["of"] || of, "given" => (state["given"] || {}).merge(given))
  end

  # The count of an upload is that of one record: an entity that stands for another
  # begins afresh.
  def self.state_of(entity, state)
    of = record_key(entity)&.to_s
    return { "of" => of } if !of.nil? && !state["of"].nil? && of != state["of"]
    state.merge!("of" => state["of"] || of)
  end

  # What another client needs to go on: all that the operations take from this entity.
  def self.token(entity, state)
    # Another thread may be sending: one look at the state is whole.
    state = state.dup
    ops = operations(entity)
    key = record_key(entity)
    match = ops.flat_map { |op| (op["args"] || []).map { |name| [name, arg_of(entity, state, op, name)] } }.to_h
      .merge(record_paths(ops).to_h { |path| [path, record_value(entity, path)] })
      .merge(key_of(entity)[0] => key).merge(entity.match_get || {})
    total = (session_of(entity)["size"] || {})["total"]
    size = state["size"] || (total.nil? ? nil : counted(record_value(entity, total)))
    held = { "size" => size, "sha256" => state["sha256"], "part" => state["part"] || fixed_part(entity),
             "parts" => state["parts"].nil? ? nil : ProjectNameStruct.clone(state["parts"]) }
    { "key" => key, "token" => { "match" => present(match), "offset" => state["offset"] || 0 }.merge(held.compact) }
  end

  # The entity that a token stands for. Its match takes what found the upload alone, so
  # that a value of the record fills no argument that happens to have its name.
  def self.resume(entity, given, invalid)
    offset, size, sha256, part, parts = given.values_at("offset", "size", "sha256", "part", "parts")
    listed = (session_of(entity)["complete"] || {})["list"]
    unless part.nil? || S.whole?(part, 1)
      raise invalid.call("holds a size of its parts that is no whole number above 0")
    end
    sent = part.nil? ? 0 : (offset + part - 1) / part
    if part.nil? ? 0 < offset : (offset % part).positive? && offset != size
      raise invalid.call("holds an offset that no part ends at")
    end
    if !parts.nil? && !(parts.is_a?(Array) && parts.none?(&:nil?))
      raise invalid.call("holds parts that are no list of what each was answered")
    end
    if parts.nil? ? 0 < sent && !listed.nil? :
        sent != parts.length && !(size == 0 && !part.nil? && parts.length == 1)
      raise invalid.call("holds another number of parts than its offset says")
    end

    name, = key_of(entity)
    ops = operations(entity)
    recorded = record_paths(ops) +
      ops.flat_map { |op| (op["args"] || []).select { |arg| args_named(entity, op, arg).empty? } }
    fresh = entity.make
    fresh.data_set(given["match"].dup)
    fresh.match_set(given["match"].select { |arg, _value| name == arg || !recorded.include?(arg) })
    state = { "offset" => offset, "size" => size, "sha256" => sha256, "part" => part, "resumed" => true }
    state["parts"] = ProjectNameStruct.clone(parts) unless parts.nil?
    { "next" => fresh, "key" => record_key(fresh), "state" => state_of(fresh, state) }
  end
end

# An entity whose upload goes in parts: each append is one part, run as an
# operation of its own, and the last is followed by the operation that
# completes the file.
class ProjectNameBinaryPartsWay < ProjectNameBinarySessionWay
  S = ProjectNameBinarySession
  P = ProjectNameBinaryParts
  U = ProjectNameUtilities
  HEARD = ProjectNameControl::HEARD

  MAX_BUFFER = 16777216
  # The refusals of a completion that no list of parts explains.
  UNEXPLAINED = [401, 403, 404, 410].freeze
  WRITES = %w[create update patch].freeze

  def initialize(to)
    super()
    @feature, @entity, @state, @source, @transfer, @ctrl =
      to.values_at("feature", "entity", "state", "source", "transfer", "ctrl")
    @ctx = @entity.get_client.get_root_ctx
    @call_name = "send()"
    @signals = true
    @session = P.session_of(@entity)
    @most = U.numeric_option(U.option(@ctx, U::OPTION["limit.buffer"]), MAX_BUFFER)
    @size = 0
    # The session's record as a load told it, for what the entity does not hold.
    @record = nil
    @ready = false
    # The hashes of the whole file, once the first append has begun them.
    @sums = nil
    @heard = {}
    @failures = 0
    @emptied = false
    @last = nil
    # The parts that the API does not hold, and those of them that are still to go again.
    @lacked = []
    @owed = []
  end

  # How far the SDK itself has counted: no request asks the API for it.
  def offset
    size = @session["size"] || {}
    unless @ready
      plugins
      paths = P.record_paths(@session.values_at("part", "complete").compact)
      paths << size["part"] if P.begun(@state).nil?
      paths << size["total"] if @source.size.nil? && @state["size"].nil?
      reach(paths.grep(String))
      @ready = true
    end
    total = size["total"].nil? ? nil : P.record_value(@entity, size["total"], @record)
    { "offset" => @state["offset"] || 0, "size" => P.counted(total), "own" => true }
  end

  # The size of each part but the last: the token's, the one that the API fixes, or
  # one that its limits allow.
  def cut(size, chunk)
    part = P.begun(@state) || P.fixed_part(@entity, @record) || chosen(size, chunk)
    following = [part, size - (@state["offset"] || 0)].min
    if @most < following && !@source.replayable
      raise @ctx.make_error("binary_source_refused", "A stream is sent in parts that " \
        "#{U::OPTION["limit.buffer"]["path"]} (#{@most} bytes) can hold, and each of this upload has " \
        "#{part}: raise it, or give a source that can be read again (bytes or a file).")
    end
    if size.zero? && stated.any? { |text| text.include?("{range}") }
      raise @ctx.make_error("binary_source_refused", "This upload states the range of each part, " \
        "and an empty file has none.")
    end
    @size = size
    @state["part"] = part
  end

  def append(cursor, offset, length, final)
    @heard = {}
    begin
      sum(cursor, offset)
      if 0 < length || (@size.zero? && !@emptied && (@state["parts"] || []).empty?)
        send_part(cursor, offset / @state["part"])
      elsif !cursor.again?(offset)
        cursor.hold(@ctx, offset, 0)
      end
      finish(cursor) if final
    rescue StandardError => e
      return failed(e)
    end
    { "offset" => offset + length, "complete" => final }
  end

  private

  # A failure that another request can mend goes to the loop, as does a session that
  # is gone. Any other ends the call, and the token stays as good as it was.
  def failed(err)
    link = err.respond_to?(:code) && err.code.to_s.start_with?("binary_link_")
    gone = !link && [404, 410].include?(S.status_of(err))
    raise err unless @heard["sent"] == true && (P.passing?(err) || gone)
    @failures += 1
    { "err" => err, "after" => (@heard["headers"] || {})["retry-after"] }
  end

  # What the model says of one part, to its own operation and to the completion.
  def stated
    P.texts_of(@session["part"]["fields"]) + P.texts_of((@session["complete"] || {})["item"])
  end

  def plugins
    unless P.hashes_in(stated + P.texts_of((@session["complete"] || {})["fields"])).empty?
      @feature._plugin(@ctx, "digest", "An upload in parts that states a hash")
    end
    return unless "link" == @session["part"]["bytes"]["kind"]
    @feature._plugin(@ctx, "indirect", "An upload whose parts go to a link")
  end

  # Loads the session once where the entity lacks one of these values.
  def reach(paths)
    return unless @session["loads"] == true && paths.any? { |path| P.record_value(@entity, path).nil? }
    names = P.args_of(@entity, { "op" => "load" }).map { |arg| arg["name"] }
    @record = P.held(ask("load", args({ "op" => "load", "args" => names })), :@_data)
  end

  def chosen(size, chunk)
    limits = @session["size"] || {}
    multiple = limits["multiple"] || 1
    max = limits["max"] || U::MAX_SAFE
    many = limits["count"].nil? ? 0 : size.fdiv(limits["count"])
    least = multiple * ([limits["min"] || 1, many, 1].max / multiple.to_f).ceil
    most = multiple * (max / multiple)
    return [most, [least, chunk - chunk % multiple].max].min if least <= most
    return [size, 1].max if size <= max
    texts = [["min", "at least ", " bytes"], ["max", "at most ", " bytes"], ["multiple", "a multiple of ", " bytes"],
             ["count", "at most ", " of them"]]
      .reject { |name,| limits[name].nil? }.map { |name, before, after| "#{before}#{limits[name]}#{after}" }
    raise @ctx.make_error("binary_source_refused", "No size of a part suits a file of #{size} bytes here: " \
      "this upload takes parts of #{texts.join(", ")}.")
  end

  def checksums(names)
    names.to_h { |name| [name, @feature.plugins["digest"]["checksum"].call(name)] }
  end

  # Begins the hashes of the whole file, of which another call can have sent the first parts.
  def sum(cursor, offset)
    return unless @sums.nil?
    @sums = checksums(P.hashes_in(P.texts_of((@session["complete"] || {})["fields"])))
    cursor.taps = @sums.values
    cursor.read(@ctx, 0, offset).each { |_chunk| nil } if !@sums.empty? && 0 < offset
  end

  # Sends one part, from memory where it fits there. What it counts as it lands is
  # set at once, so that a token taken at any time is whole.
  def send_part(cursor, index)
    part, complete = @session.values_at("part", "complete")
    offset = index * @state["part"]
    size = [@state["part"], @size - offset].min
    finish = offset + size
    @heard = {}
    bytes = if size <= @most
              ProjectNameBinarySource.new(cursor.hold(@ctx, offset, size), { "name" => @source.name, "type" => @source.type })
            else
              cursor.slice(offset, size)
            end
    sums = checksums(P.hashes_in(stated))
    bytes.open(@ctx).each { |chunk| sums.each_value { |sum| sum.update(chunk) } } unless sums.empty?
    number = (part["first"] || 1) + index
    values = { "number" => number, "offset" => offset, "size" => size, "sums" => sums,
               "range" => "bytes #{offset}-#{finish - 1}/#{@size}" }
    @transfer.merge!("part" => number, "count" => @state["offset"] || 0, "total" => @size, "attempt" => 1 + @failures)
    @transfer["tick"].call(true)

    told = ask("part", args(part, values), { "bytes" => bytes, "index" => index })
    landed = {}
    unless complete.nil? || complete["list"].nil?
      landed["parts"] = (@state["parts"] || []).dup
      landed["parts"][index] = entry(values)
    end
    if (@state["offset"] || 0) < finish
      landed.merge!("offset" => finish, "sha256" => cursor.settled(@ctx, finish))
    end
    @state.merge!(landed)
    @transfer["part"] = nil
    @last = told
    @emptied = @size.zero?
  end

  # What the completion will list of the part that has just been answered.
  def entry(values)
    item = @session["complete"]["item"]
    record, headers = @heard.values_at("record", "headers")
    at = lambda do |path|
      value = P.braced?(path) ? P.filled(path, values) : S.value_at(path, record, headers)
      next value unless value.nil?
      raise S.conflict(@ctx, "answered part #{values["number"]} without its #{path}, which the completion lists")
    end
    return item.is_a?(String) ? at.call(item) : item.transform_values(&at) unless item.nil?
    if record.nil?
      raise S.conflict(@ctx, "answered part #{values["number"]} without a record, which the completion lists")
    end
    P.unlinked(@entity, @session["part"], record)
  end

  # What an operation is given: what found the upload, then what the model names.
  def args(op, values = nil)
    given = (op["args"] || []).to_h { |name| [name, P.arg_of(@entity, @state, op, name)] }
    (op["fields"] || {}).each do |name, text|
      value = !values.nil? && P.braced?(text) ? P.filled(text, values) : P.record_value(@entity, text, @record)
      given[name] = !value.nil? && (op["text"] || []).include?(name) ? U.scalar_text(value) : value
    end
    given.compact
  end

  # Runs an operation of the upload on an instance of its own, which the caller's
  # entity learns nothing from, and hears what it was answered.
  def ask(role, args, sent = nil, control = self.control)
    op = @session[role] || { "op" => role }
    told = op["entity"].nil? ? S.copy_of(@entity) : @entity.get_client.public_send(op["accessor"])
    select = op["action"].nil? ? {} : { "$action" => op["action"] }
    @heard = control[HEARD]
    @heard["of"] = { "entity" => @entity.get_name, "key" => P.record_key(@entity), "role" => role,
                     "index" => (sent || {})["index"], "count" => count }
    if sent.nil?
      answer = told.public_send(op["op"], args.merge(select), control)
      return answer.is_a?(Array) ? answer : told
    end
    bytes = sent["bytes"]
    to = @session["part"]["bytes"]
    transfer = @feature._session_transfer
    transfer["total"] = bytes.size
    if "link" == to["kind"]
      filed = { "op" => WRITES.include?(op["op"]) ? op["op"] : "update", "action" => op["action"].to_s }
      @feature.plugins["indirect"]["write"].call(@feature, { "entity" => told, "slot" => to["slot"], "op" => op["op"],
        "select" => select, "direction" => "write", "filed" => filed, "parts" => true }, bytes, { "args" => args },
        control, transfer)
    else
      told.public_send(op["op"], args.merge(select, ("raw" == to["kind"] ? U::RAW_BODY : to["field"]) => bytes),
        control.merge("transfer" => transfer))
    end
    told
  end

  # How many parts the file has. An empty one is a part.
  def count
    part = @state["part"]
    part.nil? ? 1 : [1, (@size + part - 1) / part].max
  end

  def control
    passed = S.inner_ctrl(@ctx, @ctrl).merge("throw" => true, "paging" => nil, HEARD => {})
    explain = S.opt(@ctrl, "explain")
    explain.nil? ? passed : passed.merge("explain" => explain)
  end

  # The end of the upload: its completion where it has one, else its last part.
  def finish(cursor)
    part, complete = @session.values_at("part", "complete")
    told = complete.nil? ? @last : nil
    while !complete.nil? && told.nil?
      until @owed.empty?
        send_part(cursor, @owed[0])
        @owed.shift
      end
      begin
        told = completed(complete)
      rescue StandardError => e
        lack(cursor, e)
      end
    end
    unless (complete || part)["entity"].nil?
      @state["answer"] = complete.nil? ? @entity : told
      return
    end
    unless told.nil?
      held = P.present([[P.key_of(@entity)[0], P.record_key(@entity)]])
      @entity.instance_variable_set(:@_match, (P.held(@entity, :@_match) || {}).merge(held))
      @entity.instance_variable_set(:@_data, P.held(told, :@_data))
    end
    @state["answer"] = @entity
  end

  # An API that still puts the parts together says when to ask again.
  def completed(complete)
    options = @feature.options["session"].is_a?(Hash) ? @feature.options["session"] : {}
    attempts = U.numeric_option(options["attempts"], S::ATTEMPTS, 1)
    given = args(complete, { "size" => @size, "sums" => @sums })
    given[complete["list"]] = @state["parts"] || [] unless complete["list"].nil?
    (1..).each do |asked|
      told = ask("complete", given)
      status, headers = @heard.values_at("status", "headers")
      after = (headers || {})["retry-after"].to_s
      wait = 202 == status ? U.retry_after_ms(after, (Time.now.to_f * 1000).to_i) : nil
      return told if wait.nil?
      if attempts <= asked
        err = S.conflict(@ctx, "holds every part, and the API still works on them: send again later, " \
          "with the token, to ask it once more")
        err.status = status
        raise err
      end
      begin
        @feature._pause(@ctx, wait, S.opt(@ctrl, "signal"))
      rescue ProjectNameError
        nil
      end
    end
  end

  # A completion that was refused goes again after the parts that the API's own list
  # lacks. Without one, or where it lacks none, the refusal stands.
  def lack(cursor, refusal)
    part, held, complete = @session.values_at("part", "held", "complete")
    heard = @heard
    status = S.status_of(refusal)
    raise refusal if !status.between?(400, 499) || P.passing?(refusal) || UNEXPLAINED.include?(status)
    raise incomplete(refusal, "also after they were sent again") unless @lacked.empty?
    raise refusal if held.nil?
    begin
      records = listed(held)
    rescue StandardError => e
      raise e if @heard["sent"] == true && P.passing?(e)
      @heard = heard
      raise refusal
    end
    first = part["first"] || 1
    lacked = (0...count).reject do |index|
      entry = complete["list"].nil? ? first + index : @state["parts"][index]
      records.any? { |record| P.lists?(record, entry) }
    end
    @heard = heard
    raise refusal if lacked.empty?
    @lacked = lacked.map { |index| first + index }
    unless lacked.all? { |index| cursor.again?(index * @state["part"]) }
      raise incomplete(refusal, "and the source, a stream, cannot give them again")
    end
    @owed = lacked
  end

  # The API's own list of the parts. Each page holds one at least, which bounds how
  # many are asked for. A Hash as `paging` takes what the answer says of the next page.
  def listed(held)
    control = self.control.merge("paging" => {})
    given = args(held)
    records = []
    count.times do
      records.concat([ask("held", given, nil, control)].flatten.map(&:data_get))
      break unless control["paging"]["hasMore"] == true
    end
    records
  end

  def incomplete(refusal, why)
    err = @ctx.make_error("binary_parts_incomplete", "The API does not hold these parts of the upload: " \
      "#{@lacked.join(", ")}. It refused to complete it (HTTP #{refusal.status}), #{why}.")
    err.status = refusal.status
    err
  end
end

ProjectNameBinarySessionPartsPlugin = {
  "name" => "session-parts",
  "dialect" => "parts",
  "way" => ->(to) { ProjectNameBinaryPartsWay.new(to) },
  "found" => ->(ctx, state) { ProjectNameBinaryParts.found(ctx, state) },
  "counted" => ->(entity, state) { ProjectNameBinaryParts.state_of(entity, state) },
  "token" => ->(entity, state) { ProjectNameBinaryParts.token(entity, state) },
  "resume" => ->(entity, token, invalid) { ProjectNameBinaryParts.resume(entity, token, invalid) },
  "far" => ProjectNameBinaryPartsFar::FAR,
}.freeze
