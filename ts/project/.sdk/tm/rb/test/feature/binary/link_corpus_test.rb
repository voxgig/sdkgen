# ProjectName SDK binary feature: the shared cases of a file that goes by a link
#
# A file that goes by a link which an answer hands out, and one sent in an upload
# session at such a link: calls on a slot's handle.
require_relative "corpus_support"

module ProjectNameBinaryLinkCorpus
  C = ProjectNameBinaryCorpus
  H = ProjectNameBinarySupport

  SESSION_PLUGIN = {
    "graph" => "session-graph", "google" => "session-google", "ietf" => "session-rufh", "tus" => "session-tus",
  }.freeze

  SLOTS = H.link_slots(SESSION_PLUGIN.keys)

  # What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
  # `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
  # hands its link out, and `#ENDOP` for that of the one that completes a write.
  def self.words_of(ref, origin)
    words = origin.each_with_object({}) do |(name, url), out|
      out[name.upcase] = url
      out["#{name.upcase}HOST"] = URI.parse(url).host
    end
    key = ->(op, action) { "#{ref.entity}.#{op}#{action.to_s.empty? ? "" : ":#{action}"}" }
    writes = %w[create update patch].include?(ref.op) ? ref.op : "update"
    words.merge("SLOTOP" => key.call(ref.way == "read" ? "load" : writes, ref.slot),
      "LINKOP" => key.call(ref.op, ref.action),
      "ENDOP" => key.call((ref.complete || {})["op"], (ref.complete || {})["action"]))
  end

  # The slot that a case runs on: the first of its kind, by default of one whose link can
  # be asked for again, which no operation moves the bytes of. `apart` says whether its
  # own operation has another key than the one that hands out its link.
  def self.slot_of(want)
    # A link's form takes the encoder that only an SDK with such a body has.
    forms = (H::PROBE.get_utility.codec || {})["multipart"].respond_to?(:call)
    SLOTS.find do |ref|
      words = words_of(ref, {})
      want["way"] == ref.way && (want["kind"].nil? ? ref.kind != "record" : want["kind"] == ref.kind) &&
        [nil, ref.point["method"]].include?(want["method"]) &&
        want["direct"].nil? == H.direct_ops(ref.entity, ref.slot, ref.way).empty? &&
        (want["complete"] != true || !ref.complete.nil?) && (want["form"] != true || forms) &&
        [nil, words["SLOTOP"] != words["LINKOP"]].include?(want["apart"])
    end
  end

  def self.missing(kase)
    C.lacks_of(kase, ["indirect", SESSION_PLUGIN[kase["slot"]["session"]] || "indirect"]) ||
      (slot_of(kase["slot"]).nil? ? "a slot like #{JSON.generate(kase["slot"])}" : nil)
  end

  def self.run(raw)
    origin = C::ORIGIN.merge(raw["origin"] || {})
    ref = slot_of(raw["slot"])
    kase = C.filled_in(raw, Time.now.to_f.ceil, words_of(ref, origin)).merge("origin" => origin)
    facts = [kase["fact"] || {}].flatten.map do |fact|
      {
        "url" => "link.href", "slot" => ref.slot, "dir" => ref.way, "session" => kase["slot"]["session"],
        "complete" => kase["slot"]["complete"] == true ? ref.complete : nil,
      }.merge(fact).compact
    end
    H.stating(ref, facts) { World.new(kase, ref, facts).run }
  end

  # A case runs on a slot of this SDK, with what the model is to say of its links.
  class World < C::World
    def initialize(kase, ref, facts)
      super(kase)
      @ref = ref
      @facts = facts
      @handle = nil
      # How many links the API gave, and the URL of the last.
      @links = 0
      @url = ""
    end

    protected

    # The point that a request calls: of the link, of a completion, or of the slot's own operation.
    def point_of(which)
      return @ref.point if [nil, "link"].include?(which)
      op, action = which == "complete" ? @ref.complete.values_at("op", "action") :
        [H.direct_ops(@ref.entity, @ref.slot, @ref.way)[0], @ref.slot]
      H::CONFIG.dig("entity", @ref.entity, "op", op, "points")
        .find { |one| (action || "") == ((one["select"] || {})["$action"] || "") }
    end

    # What the API answers with a record: the case's own, and in it each part of a
    # link where the model says that it stands, as the operation's answer holds it.
    def reply(req, res, got)
      link, given = res.values_at("link", "record")
      return res if link.nil? && given.nil?
      point = point_of(req["op"])
      record = H.needs(point)[0].merge("id" => "p1").merge(given || {})
      headers = {}
      unless link.nil?
        @links += 1
        parts = { "url" => "#{@kase["origin"]["far"]}/files/take?sig=#{H.signature(@links)}" }.merge(link)
        @url = absolute(parts["url"], got.url)
        put = lambda do |path, value|
          next unless path.is_a?(String) && !value.nil?
          path.start_with?("header:") ? headers[path[7..]] = value.to_s : H.place(record, path, value)
        end
        fact = @facts[0]
        parts.each { |name, value| put.call(fact[name], value) unless name == "complete" }
        ((fact["complete"] || {})["fields"] || {}).each_value { |path| put.call(path, link["part"]) }
      end
      listed = @ref.op == "list" && point.equal?(@ref.point)
      C.recorded(point, listed ? [record] : record, headers).merge("status" => res["status"])
    end

    # Holds a request against the one expected, and says whether it leaves the API's origin.
    def check(want, got)
      wrong = ->(what) { note("wire", what) }
      api = @kase["origin"]["api"]
      if want["to"] == "api" && want["url"].nil? && want["op"] != "file"
        point = point_of(want["op"])
        path = got.url.split("?")[0][(api.length + 1)..].to_s.split("/")
        parts = point["parts"]
        unless got.url.start_with?("#{api}/") && path.length == parts.length &&
            parts.each_with_index.all? { |part, i| part.start_with?("{") || part == path[i] }
          wrong.call("it goes to #{got.url}, not to #{parts.join("/")}")
        end
        C.differs(got.method, want["method"] || point["method"], "its method").each(&wrong)
      else
        aim = { "url" => want["url"] || @url, "method" => want["method"] }.compact
        C.differs({ "url" => got.url, "method" => got.method }, aim, "it").each(&wrong)
      end
      bare = want.fetch("bare", want["to"] != "api")
      body = want["body"] || (bare ? "" : "#ANY")
      unless body == "#ANY" || got.body == bytes_of(body)
        wrong.call("its body of #{got.body.bytesize} byte(s) is not #{JSON.generate(body)}")
      end
      bare
    end

    # In test mode a mock holds a record of the slot's entity, and a file in the slot.
    def mocked(one)
      file, record = one.values_at("file", "record")
      at = ->(held) { { @ref.entity => { "p1" => held } } }
      slot = @ref.slot.empty? ? "$body" : @ref.slot
      one.reject { |name, _| %w[file record].include?(name) }.merge(
        "entity" => at.call(H.needs(@ref.point)[0].merge(record || {})),
        "binary" => file.nil? ? {} : at.call({ slot => { "type" => file["type"], "data" => bytes_of(file["body"]) } }))
    end

    # The entity is one that names its record: that of a token, where there is one.
    def start
      @handle = nil
      @ent = @client.public_send(@ref.accessor)
      if !@token.nil?
        @ent.match_set(@token["match"] || {})
      elsif @ref.kind != "record"
        @ent.data_set(H.held(@ref))
        @ent.match_set(H.held(@ref))
      end
    end

    # The handle that a step calls: a link of the caller's own, by default the last, or the
    # slot by its link alone, but where the case is about one that an operation writes as well.
    def handle_of(step)
      unless step["own"].nil?
        @url = step["own"].fetch("url", @url)
        return @client.binary.link(@url, step["own"].reject { |name, _| name == "url" })
      end
      session, direct = @kase["slot"].values_at("session", "direct")
      link = { "op" => @ref.op, "action" => @ref.action || "", "session" => session.nil? ? nil : [session] }.compact
      slot = { "action" => @ref.slot, "link" => @facts.to_h { |fact| [fact["dir"], link] } }
      unless direct.nil?
        slot.merge!(@ref.way => H.direct_ops(@ref.entity, @ref.slot, @ref.way)[0], "max" => direct)
      end
      H.bound(@ent, @ref).class.new(@ent, { @ref.slot => slot }, @ref.slot)
    end

    def call(step, ctrl)
      source, opts = step.values_at("source", "opts")
      # The last token, or else the last link's URL.
      token = C.changed({ "url" => @url }.merge(@token || {}), step["token"])
      return @client.binary.abort(token, ctrl) if step["do"] == "abort"
      if step["do"] == "call"
        answered = @ent.public_send(@ref.op, H.needs(@ref.point)[1], ctrl)
        @ent = answered.is_a?(Array) ? answered[0] : answered
        return nil
      end
      @handle = handle_of(step)
      if step["do"] == "link"
        link = @handle.link(@ref.way, opts, ctrl)
        @url = link["url"] unless link.nil?
        return link
      end
      return @handle.bytes(opts, ctrl) if step["do"] != "put"
      given = source.is_a?(String) ? source : bytes_of(source || {})
      type = source.is_a?(Hash) ? source["type"] : nil
      @handle.put(type.nil? ? given : @client.binary.bytes(given, { "type" => type }),
        step.key?("token") ? (opts || {}).merge("resume" => token) : opts, ctrl)
    end

    def token
      @handle&.token
    end

    # A link's URL as it is sent: "" where it is none.
    def absolute(url, base)
      whole = URI.join(base, url)
      whole.path = "/" if whole.path.empty?
      whole.to_s
    rescue URI::Error, ArgumentError
      ""
    end

    def outcome(out, got, token)
      held = { "link" => got, "token" => token, "info" => @handle&.info, "record" => @ent.data_get }
      wrong = held.select { |name, _| out.key?(name) }.flat_map { |name, value| C.differs(value, out[name], name) }
      if out.key?("bytes") && (got.to_s.b != bytes_of(out["bytes"]))
        wrong << "the #{got.to_s.bytesize} byte(s) read are not #{JSON.generate(out["bytes"])}"
      end
      wrong
    end
  end
end

class ProjectNameBinaryLinkCorpusTest < Minitest::Test
  %w[link session].each do |name|
    define_method("test_#{name}") { ProjectNameBinaryCorpus.run_section(self, name, ProjectNameBinaryLinkCorpus) }
  end
end
