# ProjectName SDK binary feature: the uploads in numbered parts that this SDK has
#
# What the requests of a shared case hold, by the model of each upload.
require_relative "corpus_support"

module ProjectNameBinaryUploads
  C = ProjectNameBinaryCorpus
  H = ProjectNameBinarySupport

  ACCESSOR = H.accessors(H::PROBE).freeze

  # Whether the API's own signature holds a hash of the body, which a form has none of.
  SIGNER = ((H::CONFIG["schemes"] || [])[0] || {})["hmac"] || {}
  HASHES = SIGNER.values_at("sign", "value").any? { |part| part.to_s.include?("bodyhash") }

  ROLES = %w[part complete abort held].freeze

  def self.facts_of(entity)
    H::CONFIG["entity"][entity]["session"]
  end

  def self.texts_of(item)
    item.is_a?(String) ? [item] : (item || {}).values
  end

  def self.inside(from, path)
    path.split(".").reduce(from) { |at, name| at.is_a?(Hash) ? at[name] : nil }
  end

  def self.part_size(kase)
    kase["file"]["part"] || kase["file"]["parts"][0]
  end

  def self.arguments_of(point)
    %w[params query header cookie].flat_map { |kind| (point["args"] || {})[kind] || [] }
  end

  # The names of what a load is to be given, which the model's facts leave out.
  def self.arguments_for(entity, role)
    return [] if role != "load"
    points_of(entity, { "op" => role }).flat_map { |point| arguments_of(point) }.map { |arg| arg["name"] }
  end

  def self.key_of(entity)
    id = H::CONFIG["entity"][entity]["id"] || {}
    name = id["name"] || "id"
    { "name" => name, "field" => id["field"] || name }
  end

  def self.operations(entity)
    facts_of(entity).values_at(*ROLES).compact
  end

  def self.points_of(own, op)
    (H::CONFIG.dig("entity", op["entity"] || own, "op", op["op"], "points") || [])
      .select { |point| op["action"].to_s == (point["select"] || {})["$action"].to_s }
  end

  def self.kind_of(entity)
    part, complete, abort, held, loads = facts_of(entity).values_at("part", "complete", "abort", "held", "loads")
    stated = [part["fields"], (complete || {})["item"], (complete || {})["fields"]].flat_map { |one| texts_of(one) }.join(",")
    linked = part["bytes"]["kind"] == "link"
    {
      "bytes" => part["bytes"]["kind"], "reads" => part["op"] == "load", "loads" => loads == true,
      "apart" => !part["entity"].nil? || !%w[create load].include?(part["op"]),
      "complete" => !complete.nil?, "made" => !(complete || {})["entity"].nil?, "list" => !(complete || {})["list"].nil?,
      "held" => !held.nil?, "abort" => !abort.nil?, "ranged" => stated.include?("{range}"),
      "plugins" => (stated.match?(/\{(md5|sha\d+)/) ? ["digest"] : []) + (linked ? ["indirect"] : []),
    }
  end

  # What the words of a case stand for, beside a signature.
  def self.words_of(entity)
    part, complete, abort = facts_of(entity).values_at("part", "complete", "abort")
    key = ->(op) { "#{op["entity"] || entity}.#{op["op"]}#{op["action"].nil? ? "" : ":#{op["action"]}"}" }
    first = part["first"] || 1
    numbers = (0..9).to_h { |n| ["NO#{n}", (first + n).to_s] }
    {
      "API" => C::ORIGIN["api"], "FAR" => C::ORIGIN["far"], "NO" => first.to_s,
      "MADE" => (complete || {})["entity"] || entity, "PARTOP" => key.call(part),
      "WRITEOP" => key.call(part["op"] == "load" ? part.merge("op" => "update") : part),
      "ENDOP" => key.call(complete || { "op" => "create" }), "OPENOP" => key.call({ "op" => "create" }),
      "LOADOP" => key.call({ "op" => "load" }), "GIVEUP" => (abort || {})["op"], "GIVEACT" => (abort || {})["action"] || "",
      "KEY" => key_of(entity)["name"], "FIELD" => key_of(entity)["field"],
    }.merge(numbers)
  end

  # What opens an upload: what its endpoint needs, the size of its parts where the API
  # says that, and what of this body another operation requires as well.
  def self.opening_of(entity, kase)
    size = facts_of(entity)["size"]
    ops = operations(entity)
    declared = ops.flat_map { |op| points_of(entity, op) }.flat_map { |point| arguments_of(point) }.map { |arg| arg["name"] }
    owed = ops.flat_map { |op| op["args"] || [] } - declared
    opening = H.needs(points_of(entity, { "op" => "create" })[0])[1].merge(owed.to_h { |name| [name, "#{name}-1"] })
    H.place(opening, size["part"], part_size(kase)) if (size || {})["part"].is_a?(String)
    opening
  end

  # The API's record of an upload.
  def self.record_of(entity, kase, id, given)
    size = facts_of(entity)["size"]
    record = {}
    operations(entity).flat_map { |op| texts_of(op["fields"]) }.reject { |path| path.include?("{") }
      .each { |path| H.place(record, path, "#{id}-#{path.gsub(/\W/, "-")}") }
    H.place(record, size["part"], part_size(kase)) if (size || {})["part"].is_a?(String)
    record.merge(key_of(entity)["field"] => id).merge(given || {})
  end

  # What the braces stand for in the nth part, or in the whole file after the last.
  def self.values_of(entity, kase, n)
    size, parts, hash = kase["file"].values_at("size", "parts", "hash")
    from, length = n < parts.length ? [parts.first(n).sum, parts[n]] : [0, size]
    {
      "number" => (facts_of(entity)["part"]["first"] || 1) + n, "offset" => from, "size" => length,
      "range" => "bytes #{from}-#{from + length - 1}/#{size}",
    }.merge((hash || {}).transform_values { |all| all[n] })
  end

  # What a text of the model stands for: a value alone in braces keeps its type, and a
  # text without braces is a path.
  def self.value_of(text, values, from)
    return inside(from, text) unless text.include?("{")
    lone = text[/\A\{(\w+)\}\z/, 1]
    value = lone.nil? ? text.gsub(/\{([\w:]+)\}/) { (values[$1] || "#ANY").to_s } : values[lone]
    (value || "#ANY").to_s.include?("#ANY") ? "#ANY" : value
  end

  # Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
  # which only a case gives it, in a header, and there each of the case's own arguments too.
  def self.stating(entity, kase)
    model = H::CONFIG["entity"][entity]
    session, id = model.values_at("session", "id")
    name, field = key_of(entity).values_at("name", "field")
    given = kase["session"] || {}
    fixed = (session["size"] || {})["part"].is_a?(String) ? session["size"] : { "part" => part_size(kase) }
    facts = { "slot" => { "action" => "whole" } }.merge(C.changed(session, given))
    facts["size"] = kase.fetch("size", fixed)
    facts.delete("slot") if given.key?("slot") && given["slot"].nil?
    facts.compact!
    undo = []
    ["open", "load", *ROLES].each do |role|
      op = facts[role]
      fields = (op || {})["fields"] || {}
      added = (kase["args"] || {}).transform_values { |reqd| reqd[role] }.compact
      # The model names the key of the record, which a case can spell otherwise.
      facts[role] = op.merge(
        "args" => (op["args"] || []) + added.keys,
        "fields" => fields.transform_values { |text| text == field ? kase["key"] || field : text },
      ) unless op.nil?
      stated = fields.keys.select { |arg| arg.start_with?("x-") }.to_h { |arg| [arg, false] }.merge(added)
        .map { |arg, reqd| { "name" => arg, "orig" => arg, "type" => "`$STRING`", "kind" => "header", "reqd" => reqd } }
      points_of(entity, op || { "op" => role == "open" ? "create" : role }).each do |point|
        args = point["args"]
        undo << -> { point["args"] = args }
        point["args"] = (args || {}).merge("header" => ((args || {})["header"] || []) + stated)
      end
    end
    model.merge!("session" => facts, "id" => { "name" => name, "field" => kase["key"] || field })
    yield
  ensure
    undo&.reverse_each(&:call)
    model&.merge!("session" => session, "id" => id)
  end

  def self.uploads_for(kase)
    names = ACCESSOR.keys.sort.select { |entity| (facts_of(entity) || {})["dialect"] == "parts" }
    names.select do |entity|
      kind = kind_of(entity)
      kind["plugins"].all? { |name| H.has?(name) } &&
        (kase["upload"] || {}).all? { |name, want| [want].flatten.include?(kind[name]) }
    end
  end
end
