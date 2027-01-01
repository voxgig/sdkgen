# ProjectName SDK binary feature: what the suites of its links and uploads share
require "digest"
require "json"
require "time"
require_relative "../../../ProjectName_sdk"
require_relative "../../runner"

module ProjectNameBinarySupport
  Runner = ProjectNameTestRunner

  def self.sdk(opts)
    ProjectNameSDK.new(Runner.at_path(opts))
  end

  PROBE = sdk({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false } })
  CONFIG = ProjectNameConfig.shared_config
  # The plugins this SDK was generated with, as the active feature holds them.
  PLUGINS = sdk({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false },
    "feature" => { "binary" => { "active" => true } } })._binary.plugins.keys.sort

  # A slot and the operation that moves its bytes or hands out its link. `kind` is how
  # its link is come by: an "action" hands one out at each call, a "load" answers the
  # record that states one, and what a create or an update answered, the "record", is the
  # only one that will. `complete` is the operation that ends a write.
  Slot = Struct.new(:entity, :accessor, :slot, :op, :point, :way, :kind, :complete, keyword_init: true) do
    def action
      (point["select"] || {})["$action"]
    end
  end

  def self.has?(plugin)
    PLUGINS.include?(plugin)
  end

  def self.featured?(name)
    !(CONFIG["feature"] || {})[name].nil?
  end

  def self.accessors(client)
    client.public_methods(false).select { |name| name.to_s.match?(/\A[A-Z]/) }.each_with_object({}) do |name, out|
      entity = begin
        client.public_send(name)
      rescue StandardError
        next
      end
      out[entity.get_name] = name if entity.respond_to?(:get_name) && !(CONFIG["entity"] || {})[entity.get_name].nil?
    end
  end

  # What a call on a point needs: a value for each path parameter and each
  # field its selector requires (the match), and those with its action (the data).
  def self.needs(point)
    names = (point["parts"] || []).map { |part| part.to_s[/\A\{(.+)\}\z/, 1] } +
      ((point["args"] || {})["params"] || []).map { |param| param["name"] } +
      ((point["select"] || {})["exist"] || [])
    match = names.compact.to_h { |name| [name, "p1"] }
    action = (point["select"] || {})["$action"]
    [match, action.nil? ? match : match.merge("$action" => action)]
  end

  # Headers that state a transfer's length, range or condition.
  TRANSFER_HEADERS = %w[accept-encoding content-length if-match if-none-match if-range range].freeze

  # Headers that the client, a transfer, or a feature that is on, sends by itself.
  SET_HEADERS = (TRANSFER_HEADERS + %w[accept content-digest content-type cookie idempotency-key
    repr-digest traceparent user-agent x-client-id x-request-id x-span-id x-trace-id] +
    ((CONFIG["options"] || {})["headers"] || {}).keys.map(&:downcase)).freeze

  # What a slot's entity holds: what the endpoint requires, less each transfer header, and
  # less any other header sent by itself where the endpoint is its operation's only one.
  def self.held(slot)
    lone = CONFIG.dig("entity", slot.entity, "op", slot.op, "points").length == 1
    sent = ((slot.point["args"] || {})["header"] || [])
      .select { |arg| (lone ? SET_HEADERS : TRANSFER_HEADERS).include?((arg["orig"] || arg["name"]).to_s.downcase) }
    needs(slot.point)[0].except(*sent.map { |arg| arg["name"] })
  end

  def self.bound(ent, slot)
    slot.slot.empty? ? ent.binary : ent.binary(slot.slot)
  end

  def self.handle(client, slot)
    ent = client.public_send(slot.accessor)
    ent.data_set(held(slot))
    ent.match_set(held(slot))
    [ent, bound(ent, slot)]
  end

  # The slots, as the generator makes them: each link a point states, by its slot
  # and direction, an action's first, then a plain load's, then a plain create's.
  # One that opens an upload session of `sessions` comes after any to the file.
  def self.link_slots(sessions = [])
    acc = accessors(PROBE)
    CONFIG["entity"].keys.sort.select { |entity| acc.key?(entity) }.flat_map do |entity|
      ops = CONFIG["entity"][entity]["op"] || {}
      found = %w[load list create update patch remove].flat_map do |op|
        ((ops[op] || {})["points"] || []).flat_map do |point|
          plain = (point["select"] || {})["$action"].nil?
          kind = !plain ? "action" : op == "load" ? "load" : "record"
          rank = !plain ? 0 : op == "load" ? 1 : op == "create" ? 2 : 3
          (point["links"] || []).filter_map do |fact|
            session = fact["session"]
            next unless session.nil? || (fact["dir"] == "write" && sessions.include?(session))
            [rank + (session.nil? ? 0 : 4), Slot.new(entity: entity, accessor: acc[entity], slot: fact["slot"], op: op,
              point: point, way: fact["dir"], kind: kind, complete: fact["complete"])]
          end
        end
      end
      found.each_with_index.sort_by { |(rank, _), i| [rank, i] }.map { |(_, slot), _| slot }
        .uniq { |slot| [slot.slot, slot.way] }
    end
  end

  # The operations that move the slot's bytes themselves, each with the type it declares.
  def self.direct_ways(entity, slot, way)
    side = way == "read" ? "response" : "body"
    (way == "read" ? %w[load] : %w[create update patch]).filter_map do |op|
      point = (CONFIG.dig("entity", entity, "op", op, "points") || []).find do |one|
        (one[side] || {})["kind"] == "raw" && one[side]["binary"] == true &&
          slot == ((one["select"] || {})["$action"] || "")
      end
      { "op" => op, "media" => point[side]["media"] } unless point.nil?
    end
  end

  def self.direct_ops(entity, slot, way)
    direct_ways(entity, slot, way).map { |one| one["op"] }
  end

  # Runs with the slot's links stated as `facts`, in place of the model's.
  def self.stating(slot, facts)
    entity = CONFIG["entity"][slot.entity]
    kept = [slot.point["links"], entity["links"]]
    slot.point["links"] = facts
    entity["links"] = (entity["links"] || []) + facts.map { |fact| fact["url"] }
    yield
  ensure
    slot.point["links"], entity["links"] = kept
  end

  def self.place(into, path, value)
    *names, last = path.split(".")
    names.reduce(into) { |at, name| at[name] ||= {} }[last] = value
  end

  # The endpoint that ends a write of the slot.
  def self.completing(slot)
    op, action = (slot.complete || {}).values_at("op", "action")
    (CONFIG.dig("entity", slot.entity, "op", op, "points") || [])
      .find { |one| (action || "") == ((one["select"] || {})["$action"] || "") }
  end

  # Puts each part of a link in a record where the model's `fact` says that it stands.
  # Answers the headers that state the others.
  def self.linked(record, fact, parts)
    headers = {}
    put = lambda do |path, value|
      next unless path.is_a?(String) && !value.nil?
      path.start_with?("header:") ? headers[path[7..]] = value.to_s : place(record, path, value)
    end
    parts.each { |name, value| put.call(fact[name], value) unless name == "complete" }
    ((fact["complete"] || {})["fields"] || {}).each_value { |path| put.call(path, parts["part"]) }
    headers
  end

  def self.refused
    yield
    raise "expected a refusal"
  rescue ProjectNameError => e
    e
  end

  # Each link's own signature, a secret by its length.
  def self.signature(count)
    "Zq8tLmW2xYb4Rk0c#{count}"
  end

  CANARY = "canary-t7Yh3Kq9"
  # The credential the client's scheme sends, as the scheme places it.
  AUTH = !(Runner.at_home(CONFIG["options"] || {}) || {})["auth"].nil?
  SECRETS = ["cred-t5Rw8Zp1", "cred-u6Sx9Aq2", "cred-bought-m3Nj7", CANARY].freeze
  BASIC = ["#{SECRETS[0]}:#{SECRETS[1]}"].pack("m0")

  def self.credentialed(extra = {})
    opts = AUTH ? Runner.credential(SECRETS[0], SECRETS[1]) : {}
    Runner.place(opts, "auth.active", true) if AUTH
    opts.merge("headers" => { "x-canary" => CANARY, "cookie" => "sid=#{CANARY}" }).merge(extra)
  end

  def self.quoted(err)
    [err.message, err.full_message(highlight: false), err.inspect,
     err.respond_to?(:to_json) ? err.to_json : ""].join("\n")
  end

  # What a feature keeps, and what a link call is filed under.
  def self.kept(client)
    JSON.generate(%w[audit cache clienttrack cost debug idempotency metrics proxy rbac retry telemetry]
      .map { |name| record(client, name) })
  end

  def self.record(client, feature)
    client.instance_variable_get(:"@_#{feature}")
  end

  def self.in_future(seconds)
    (Time.now.utc + seconds).iso8601(3)
  end
end
