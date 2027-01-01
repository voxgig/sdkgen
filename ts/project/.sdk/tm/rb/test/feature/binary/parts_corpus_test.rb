# ProjectName SDK binary feature: the shared cases of a file that an entity sends in numbered parts
#
# Each runs on every upload of this SDK that it is for, with what it states in place of
# the model's facts.
require_relative "parts_uploads"

module ProjectNameBinaryPartsCorpus
  C = ProjectNameBinaryCorpus
  H = ProjectNameBinarySupport
  U = ProjectNameBinaryUploads

  def self.missing(kase)
    C.lacks_of(kase, ["session-parts"]) ||
      (U.uploads_for(kase).empty? ? "an upload like #{JSON.generate(kase["upload"] || {})}" : nil)
  end

  def self.run(raw)
    U.uploads_for(raw).flat_map do |entity|
      U.stating(entity, raw) do
        kase = C.filled_in(raw, Time.now.to_i, U.words_of(entity)).merge("origin" => C::ORIGIN)
        World.new(kase, entity).run.map { |what| "#{what} (#{entity})" }
      end
    end
  end

  class World < C::World
    def initialize(kase, entity)
      super(kase)
      @entity = entity
      @opening = U.opening_of(entity, kase)
      @open = U::HASHES && U.kind_of(entity)["bytes"] == "form"
      # How many uploads the API has opened, its record of each by its key, and of the one
      # that the entity stands for.
      @uploads = 0
      @records = {}
      @record = nil
      # What a completion is to list of each part that the API was sent.
      @entries = []
      # How many parts were asked for, and the link of the last.
      @asked = 0
      @url = ""
      # What the upload's entity held before a send, and what it is to hold, or answer, after it.
      @before = nil
      @made = nil
    end

    protected

    def values_of(n)
      U.values_of(@entity, @kase, n)
    end

    # What a request is to give its endpoint, by the model's names.
    def args_of(role, n)
      op = U.facts_of(@entity)[role] || {}
      key = U.key_of(@entity)
      names = role == "open" ? @opening.keys : op["args"] || U.arguments_for(@entity, role)
      args = names.to_h { |name| [name, @opening[name]] }
      (op["fields"] || {}).each do |name, text|
        value = U.value_of(text, values_of(n), @record)
        args[name] = !value.nil? && (op["text"] || []).include?(name) ? value.to_s : value
      end
      args[key["name"]] = (@record || {})[key["field"]] if op["entity"].nil? && role != "open"
      args[op["list"]] = @entries.first(@kase["file"]["parts"].length) if role == "complete" && !op["list"].nil?
      args.compact
    end

    # The endpoint that a request is for: the one that asks for the most of what it is given.
    def point_of(role, args)
      op = U.facts_of(@entity)[role] || { "op" => role == "open" ? "create" : role }
      asks = ->(point) { (point["select"] || {})["exist"] || [] }
      U.points_of(@entity, op).select { |point| asks.call(point).all? { |name| !args[name].nil? } }
        .each_with_index.min_by { |point, i| [-asks.call(point).length, i] }&.first
    end

    # The bytes of the file that a form has under a name.
    def file_in(body, field)
      from = body.index("\r\n\r\n", body.index("; name=\"#{field}\"")) + 4
      body.byteslice(from, body.index("\r\n#{body[0, body.index("\r\n")]}", from) - from)
    end

    def check(want, got)
      wrong = ->(what) { note("wire", what) }
      role = want["op"] == "ask" ? "part" : want["op"]
      n = want["part"] || @kase["file"]["parts"].length
      offset, size = values_of(n).values_at("offset", "size")
      is_part = lambda do |bytes|
        wrong.call("its #{bytes.bytesize} byte(s) are not part #{n}") if bytes != bytes_of({ "from" => offset, "size" => size })
      end
      if role == "leg"
        C.differs({ "url" => got.url, "method" => got.method }, { "url" => @url, "method" => "PUT" }, "it").each(&wrong)
        is_part.call(got.body)
        return true
      end
      args = args_of(role, n)
      point = point_of(role, args)
      parts = (point || {})["parts"] || []
      url, query = got.url.split("?", 2)
      path = parts.map { |part| part.sub(/\A\{(.+)\}\z/) { URI.encode_www_form_component(args[$1].to_s) } }
      C.differs({ "method" => got.method, "url" => url },
        { "method" => (point || {})["method"], "url" => "#{C::ORIGIN["api"]}/#{path.join("/")}" }, "it").each(&wrong)

      kind, field = U.facts_of(@entity)["part"]["bytes"].values_at("kind", "field")
      is_part.call(kind == "raw" ? got.body : file_in(got.body, field)) if want["op"] == "part"
      typed = !got.body.empty? && got.headers["content-type"].to_s.start_with?("application/json")
      json = typed ? JSON.parse(got.body) : {}
      searched = URI.decode_www_form(query.to_s).to_h
      args.reject { |name, _| parts.include?("{#{name}}") }.each do |name, value|
        asked, header = %w[query header].map { |one| (((point || {})["args"] || {})[one] || []).find { |arg| name == arg["name"] } }
        is = if !asked.nil? then searched[asked["orig"] || name]
             elsif !header.nil? then got.headers[(header["orig"] || name).downcase]
             else json[name]
             end
        next if value == "#ANY" ? !is.nil? : is == (asked.nil? && header.nil? ? value : value.to_s)
        wrong.call("its #{name} is #{is.inspect}, not #{value.inspect}")
      end
      false
    end

    # What the API answers, where the case does not say it: a part with values for the
    # completion to list, which a link's bytes are answered with in part.
    def reply(req, res, _got)
      return res if res["record"].nil? && !(res["status"].nil? && res["body"].nil?)
      complete = U.facts_of(@entity)["complete"]
      role = req["op"] == "ask" ? "part" : req["op"]
      item = (complete || {})["item"]
      tags = lambda do |n|
        U.texts_of(item).select { |path| path.start_with?("header:") }.to_h { |path| [path[7..], "\"tag-#{n}\""] }
      end
      return { "headers" => tags.call(@asked) } if role == "leg"

      point = point_of(role, role == "open" ? @opening : args_of(role, req["part"] || 0))
      if role == "open"
        @uploads += 1
        @entries = []
        @made = nil
        @record = U.record_of(@entity, @kase, "up-#{@uploads}", res["record"])
      end
      if role == "load"
        @record = @opening.merge(U.record_of(@entity, @kase, @record[U.key_of(@entity)["field"]], res["record"]))
      end
      headers = res["headers"] || {}
      if role == "complete"
        made = complete["entity"].nil? ? @record : { U.key_of(complete["entity"])["field"] => "made-1" }
        @made = C.changed(made.merge("title" => "finished"), res["record"] || {})
        return res.merge(C.recorded(point, @made, headers))
      end
      if role == "held"
        return C.recorded(point, res["record"], headers) unless res["record"].nil?
        # The API lists its parts in records of its own, with their tags bare of quotes. It
        # gives the number of each only where the completion lists nothing.
        records = res["parts"].map do |n|
          next { "no" => values_of(n)["number"] } if (complete || {})["list"].nil?
          @entries[n].is_a?(Hash) ? @entries[n] : { "tag" => @entries[n] }
        end
        return C.recorded(point, JSON.parse(JSON.generate(records).gsub('\"', "")), headers)
      end
      return C.recorded(point, @record, headers) if role != "part"

      part_reply(req, point, item, tags)
    end

    def part_reply(req, point, item, tags)
      part, complete = U.facts_of(@entity).values_at("part", "complete")
      ends = complete.nil? && part["entity"].nil?
      n = @asked += 1
      record = (ends ? @record : { "id" => "part-#{n}" }).merge("note" => "n#{n}")
      U.texts_of(item).reject { |path| path.match?(/[{:]/) || path == "id" }
        .each { |path| H.place(record, path, "value-#{n}") }
      headers = tags.call(n)
      at = lambda do |path|
        path.start_with?("header:") ? headers[path[7..]] : U.value_of(path, values_of(req["part"]), record)
      end
      @entries[req["part"]] = item.nil? ? record.dup : item.is_a?(String) ? at.call(item) : item.transform_values(&at)
      @made = record if ends
      if req["op"] == "ask"
        fact = point["links"].find { |one| one["dir"] == "write" && part["bytes"]["slot"] == one["slot"] }
        @url = "#{C::ORIGIN["far"]}/parts/#{n}?sig=#{H.signature(n)}"
        H.place(record, fact["url"], @url)
        H.place(record, fact["expires"], H.in_future(3600)) unless fact["expires"].nil?
      end
      C.recorded(point, record, headers)
    end

    # A new client's entity stands for the upload that there is.
    def start
      @ent = @client.public_send(U::ACCESSOR[@entity])
      @ent.data_set(@opening.merge(@record)) unless @record.nil?
    end

    # In test mode a mock holds records of each entity that an upload's file can go to.
    def mocked(one)
      facts = U.facts_of(@entity)
      others = [facts["complete"], facts["slot"]].map { |to| (to || {})["entity"] }.compact
      others = [] if one["empty"] == true
      one.reject { |name, _| name == "empty" }
        .merge("entity" => others.to_h { |name| [name, { "p1" => {}, "p2" => {} }] })
    end

    def call(step, ctrl)
      part, complete, abort = U.facts_of(@entity).values_at("part", "complete", "abort")
      name, field = U.key_of(@entity).values_at("name", "field")
      named = ->(names) { names.to_h { |one| [one, @opening[one]] }.compact }
      @before = nil
      # A step can name another upload, by what it loads or by its match.
      key = (step["give"] || {}).merge(step["match"] || {})[name]
      @record = @records.fetch(key.to_s, {}).merge(field => key) unless key.nil? || step["do"] == "open"
      case step["do"]
      when "open"
        @record = nil
        @ent.create(C.changed(@opening, step["give"] || {}), ctrl)
        @record ||= @ent.data_get
        @records[@record[field].to_s] = @record
        nil
      when "load"
        given = { name => @record[field] }.merge(step["give"] || {})
        @ent.load(named.call(U.arguments_for(@entity, "load")).merge(given), ctrl)
        nil
      when "give up"
        @ent.public_send(abort["op"], named.call(abort["args"] || []).merge({ "$action" => abort["action"] }.compact), ctrl)
      when "abort"
        @client.binary.abort(@token, ctrl)
      else
        @ent = @client.public_send(U::ACCESSOR[@entity]).resume(C.changed(@token, step["token"])) unless step["token"].nil?
        @ent.match_set(@opening.merge(@ent.match_get, step["match"])) unless step["match"].nil?
        @ent.data_set(C.changed(@ent.data_get, step["data"])) unless step["data"].nil?
        send_file(step, ctrl, part["bytes"]["kind"] == "link", complete.nil?)
      end
    end

    # A link is asked for each part before its bytes go, and nothing completes an upload
    # that its last part ends.
    def send_file(step, ctrl, linked, whole)
      @kase["file"]["parts"] = step["parts"] || @kase["file"]["parts"]
      @wire = @wire.reject { |one| whole && one["req"]["op"] == "complete" }.flat_map do |one|
        req, res = one.values_at("req", "res")
        leg = { "req" => { "op" => "leg", "part" => req["part"], "headers" => { "content-type" => "#ANY" } }, "res" => res }
        next [leg] if req["op"] == "leg"
        next [{ "req" => req.merge("op" => "ask") }, leg] if linked && req["op"] == "part"
        [{ "req" => req.merge("op" => linked || req["op"] != "ask" ? req["op"] : "part"), "res" => res }]
      end
      held = @ent.data_get
      given = step["source"] || {}
      source = bytes_of({ "size" => @kase["file"]["size"] }.merge(given.reject { |one, _| %w[name type].include?(one) }))
      source = @client.binary.bytes(source, given.slice("name", "type")) unless given["name"].nil?
      answer = @ent.send(source, step["opts"], ctrl)
      @before = held
      answer
    end

    def token
      @ent.token
    end

    # What send() leaves: the token, the entity that it answers, and in test mode the file.
    def outcome(out, got, token)
      part, complete, slot = U.facts_of(@entity).values_at("part", "complete", "slot")
      wrong = out.key?("token") ? C.differs(token, out["token"], "the token") : []
      is = ->(what, value, want) { wrong << "#{what} is #{value.inspect}, not #{want.inspect}" if value != want }
      unless (out["token"] || {})["offset"].nil? || @entries.empty?
        sizes = @kase["file"]["parts"]
        went = (0...sizes.length).count { |n| values_of(n)["offset"] < token["offset"] || @kase["file"]["size"].zero? }
        is.call("what the token lists", token["parts"], (complete || {})["list"].nil? || went.zero? ? nil : @entries.first(went))
      end
      unless @before.nil?
        other = (complete || {})["entity"]
        if other.nil?
          is.call("what send() answers", got.equal?(@ent), true)
        else
          is.call("the entity that send() answers", got&.get_name, other)
          is.call("the record of the upload", @ent.data_get, @before)
        end
        if out["made"].nil?
          # The entity keeps its record where nothing that it sends answers one.
          own = complete.nil? && !part["entity"].nil? ? @before : @records[got&.data_get&.[](U.key_of(@entity)["field"]).to_s]
          is.call("the record of the file", got&.data_get, @made || (other.nil? ? own : got&.data_get))
        else
          is.call("the record of the file", got.data_get[U.key_of(other || @entity)["field"]], out["made"])
        end
      end
      out.key?("slot") ? wrong + filed(slot || {}, out["slot"]) : wrong
    end

    def filed(slot, want)
      slots = @client.features.find { |one| one.name == "test" }.slots
      of = slot["entity"] || @entity
      id = (want || {})["id"] || (of == @entity ? @ent.data_get[U.key_of(@entity)["field"]] : "p1")
      held = ((slots[of] || {})[id] || {})[slot["action"]]
      return held.nil? ? [] : ["the slot holds a file"] if want.nil?
      C.differs(held, want.reject { |name, _| name == "id" }, "the file in the slot")
    end
  end
end

class ProjectNameBinaryPartsCorpusTest < Minitest::Test
  def test_parts
    ProjectNameBinaryCorpus.run_section(self, "parts", ProjectNameBinaryPartsCorpus)
  end
end
