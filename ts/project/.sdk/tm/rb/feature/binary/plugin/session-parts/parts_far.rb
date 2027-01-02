# ProjectName SDK binary feature: the far end of an upload in parts
#
# The API where a file goes in parts, as the mock of test mode stands for it. The
# mock calls it under its lock.
require_relative "../../../../core/control"
require_relative "../../../../utility/param"
require_relative "../../binary_session"

module ProjectNameBinaryPartsFar
  S = ProjectNameBinarySession

  # How large the parts are of an upload whose create says nothing of it.
  PART_SIZE = 8388608
  # Answered where a request's body is needed, and was not given.
  BODY = :body

  def self.upload_key(entity, key)
    [entity, key.to_s]
  end

  def self.field_of(model)
    (model["id"] || {})["field"] || "id"
  end

  # None where the upload has ended, or its record is gone.
  def self.upload_of(mock, ctx)
    of = ctx.ctrl.heard["of"]
    model = ctx.config["entity"][of["entity"]]
    at = upload_key(of["entity"], of["key"])
    record = (mock.records[of["entity"]] || {}).values.find { |one| of["key"].to_s == one[field_of(model)].to_s }
    mock.uploads[at] = [] unless mock.uploads.key?(at)
    parts = mock.uploads[at]
    return nil if record.nil? || parts.nil?
    of.merge("at" => at, "record" => record, "session" => model["session"], "parts" => parts)
  end

  def self.there(upload)
    upload["parts"].first(upload["count"]).reject { |part| part.nil? || part["data"].nil? }
  end

  # The paths that an operation, or an entry of a list, takes its values from.
  def self.paths_in(texts)
    (texts.is_a?(String) ? [texts] : (texts || {}).values).reject { |path| path.include?("{") }
  end

  # Puts a value at each of these paths where the record has none, as the API would.
  def self.fill(record, paths, value = nil)
    paths.reject { |path| path.start_with?(S::HEADER) }.each do |path|
      next unless ProjectNameStruct.getpath(record, path).nil?
      ProjectNameStruct.setpath(record, path, value || "#{record["id"]}-#{path}")
    end
  end

  # The record of another entity that an upload's own names, else the first there is.
  def self.beside(mock, entity, record)
    all = mock.records[entity] || {}
    all[record["#{entity}_id"]] || all[all.keys.min]
  end

  # Answers a call of the way's. Any other is the mock's to answer.
  def self.answer(mock, ctx, fetchdef, respond, data)
    role = ((ctx.ctrl&.heard || {})["of"] || {})["role"]
    return ended(mock, ctx) if role.nil?
    upload = upload_of(mock, ctx)
    return respond.call(404, nil, { "statusText" => "Not found" }) if upload.nil?
    case role
    when "part" then part(mock, ctx, upload, fetchdef, respond, data)
    when "complete" then complete(mock, upload, respond)
    when "held" then respond.call(200, there(upload).map { |one| one["record"] })
    end
  end

  # The call with which the model gives an upload up is the caller's own.
  def self.ended(mock, ctx)
    model = (ctx.config || {}).dig("entity", ctx.op.entity) || {}
    abort = (model["session"] || {})["abort"]
    if !abort.nil? && abort["entity"].nil? && abort["op"] == ctx.op.name &&
        abort["action"] == (ctx.point || {}).dig("select", "$action")
      key = ProjectNameUtilities.param_value(ctx, ctx.point, (model["id"] || {})["name"] || "id")
      mock.uploads[upload_key(ctx.op.entity, key)] = nil
    end
    nil
  end

  # An upload begins with its record, which has what its operations take from it.
  def self.opened(mock, ctx, record)
    model = (ctx.config || {}).dig("entity", ctx.op.entity) || {}
    session = model["session"] || {}
    return if S::PARTS != session["dialect"] || !(ctx.point || {}).dig("select", "$action").nil?
    size = session["size"] || {}
    mock.uploads.delete(upload_key(ctx.op.entity, record[field_of(model)]))
    fill(record, session.values_at("part", "complete", "abort", "held").compact.flat_map { |one| paths_in(one["fields"]) })
    fill(record, size["part"].is_a?(String) ? [size["part"]] : [], [size["max"] || PART_SIZE, PART_SIZE].min)
  end

  def self.part(mock, ctx, upload, fetchdef, respond, data)
    record, session, index = upload.values_at("record", "session", "index")
    entity, bytes, first = session["part"].values_at("entity", "bytes", "first")
    linked = "link" == bytes["kind"]
    return BODY if data.nil? && !linked
    number = (first || 1) + index
    told = (session["complete"] || entity).nil? ? ProjectNameStruct.clone(record) : { "id" => "#{record["id"]}-#{number}" }
    fill(told, paths_in((session["complete"] || {})["item"]))
    upload["parts"][index] = { "record" => { "number" => number }.merge(told) }
    headers = linked ? mock.linked(ctx, told) :
      keep(mock, upload, mock.tagged(mock.file_sent(fetchdef["headers"], bytes["field"], data)))
    respond.call(200, told, { "headers" => headers })
  end

  # Takes the bytes of a part at its link. Nil where they are of no part.
  def self.takes(mock, ctx, sent)
    return nil if (ctx.ctrl&.heard || {})["of"].nil?
    upload = upload_of(mock, ctx)
    upload.nil? ? {} : keep(mock, upload, sent)
  end

  # The last part ends an upload that no operation completes.
  def self.keep(mock, upload, sent)
    at, session, parts, index, count = upload.values_at("at", "session", "parts", "index", "count")
    headers = paths_in((session["complete"] || {})["item"]).select { |path| path.start_with?(S::HEADER) }
      .to_h { |path| [path.delete_prefix(S::HEADER).downcase, sent["etag"]] }
    parts[index] = { "data" => sent["data"], "record" => ((parts[index] || {})["record"] || {}).merge(headers) }
    if session["complete"].nil? && index + 1 == count && count == there(upload).length
      join(mock, upload)
      mock.uploads.delete(at)
    end
    headers
  end

  def self.complete(mock, upload, respond)
    record, count = upload.values_at("record", "count")
    entity = upload["session"]["complete"]["entity"]
    has = there(upload).length
    made = entity.nil? ? record : beside(mock, entity, record)
    if has < count || made.nil?
      return respond.call(400, nil, { "statusText" => has < count ?
        "The upload has #{has} of its #{count} parts" : "The mock has no #{entity} for the upload to go to" })
    end
    join(mock, upload)
    mock.uploads[upload["at"]] = nil
    respond.call(200, ProjectNameStruct.clone(made))
  end

  def self.join(mock, upload)
    slot = upload["session"]["slot"]
    return if slot.nil?
    to = slot["entity"] || upload["entity"]
    made = to == upload["entity"] ? upload["record"] : beside(mock, to, upload["record"])
    return if made.nil?
    mock.bytes[mock.slot_key(to, made["id"], slot["action"])] = mock.tagged({
      "data" => there(upload).map { |one| one["data"] }.join.b, "type" => "application/octet-stream", "untyped" => true,
    })
  end

  FAR = {
    "answer" => method(:answer).to_proc, "opened" => method(:opened).to_proc, "takes" => method(:takes).to_proc,
  }.freeze
end
