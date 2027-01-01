# ProjectName SDK binary feature: a file that an entity sends in numbered parts
#
# What the shared cases cannot say: streams and files on a disk, requests on a socket, a
# call given up on, threads, memory, and what a program runs by hand in test mode. Every
# upload of this SDK goes to a server that is the API, and to one that is the storage
# its links lead to.
require_relative "link_support"
require_relative "parts_uploads"

module ProjectNameBinaryFarParts
  F = ProjectNameBinaryFar
  H = ProjectNameBinarySupport
  U = ProjectNameBinaryUploads

  PART = 1000
  SIZE = 2600
  # No run of these bytes comes twice, so a part says itself where it stands.
  FILE = Array.new(90) { |i| Digest::SHA256.digest("block #{i}") }.join.byteslice(0, SIZE).freeze
  SUMS = { "md5" => Digest::MD5, "sha1" => Digest::SHA1, "sha256" => Digest::SHA256, "sha512" => Digest::SHA512 }.freeze
  JSON_TYPE = { "content-type" => "application/json" }.freeze

  # A part that the API has: where it stands, what came, the API's record of it, and what
  # the completion is to list.
  Part = Struct.new(:offset, :size, :bytes, :record, :entry)

  # An upload that the API has open, with the digest of all that came for it.
  Upload = Struct.new(:id, :record, :parts, :sum, :gone) do
    # The last version of each part, in the order of the file.
    def held
      parts.reverse.uniq(&:offset).sort_by(&:offset)
    end
  end

  # One upload of the SDK, as the model states it, and the servers that take it.
  class World
    attr_reader :entity, :uploads, :wrong, :took, :names
    # The length of the file, and what answers the nth request of a kind in the usual
    # answer's place: "part" is the one that holds its bytes.
    attr_accessor :size, :says

    def initialize(entity, kase)
      @entity = entity
      @part = U.part_size(kase)
      @size = kase["file"]["size"]
      @facts = U.facts_of(entity)
      @opening = U.opening_of(entity, kase)
      @kase = kase
      @uploads = []
      @wrong = []
      @places = {}
      @count = 0
      @lock = Mutex.new
      @servers = [F::Server.new { |got| guard(got) { speak(got) } }, F::Server.new { |got| guard(got) { store(got) } }]
      @api = "http://127.0.0.1:#{@servers[0].port}"
      @far = "http://localhost:#{@servers[1].port}"
      clear
    end

    def close
      @servers.each(&:close)
    end

    def clear
      @asked = []
      @took = []
      @names = []
      @says = nil
    end

    def kind
      U.kind_of(@entity)
    end

    def completes?
      !@facts["complete"].nil?
    end

    # The client's credential, but where a signer would refuse the parts.
    def client(binary = {}, features = {}, opts = {})
      F.client(@api, binary, features, U::HASHES && kind["bytes"] == "form" ? opts : H.credentialed(opts))
    end

    # The entities beside its own that an upload's file goes to, or is completed into.
    def beside
      @facts.values_at("complete", "slot").map { |to| (to || {})["entity"] }.compact
    end

    # What names the record of each that an upload is for.
    def naming(id)
      beside.to_h { |name| ["#{name}_id", id] }
    end

    # A client in test mode, with records for a file to go to.
    def offline(ids = ["p1"])
      ProjectNameSDK.test({ "entity" => beside.to_h { |name| [name, ids.to_h { |id| [id, {}] }] } },
        ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true } } }))
    end

    def fresh(client)
      client.public_send(U::ACCESSOR[@entity])
    end

    # An entity whose upload is open, with the requests before it forgotten.
    def opened(client, more = {})
      ent = fresh(client)
      ent.create(@opening.merge(more))
      clear
      ent
    end

    # The requests so far, but for those that ask for a link.
    def roles
      @asked - ["ask"]
    end

    # The requests of so many parts of an upload, and of its completion.
    def flow(parts = 3)
      (["part"] * parts) + (completes? ? ["complete"] : [])
    end

    def file(upload = @uploads.last)
      upload.held.map(&:bytes).join
    end

    def sizes(upload = @uploads.last)
      upload.held.map(&:size)
    end

    # How much of the last upload the API has lost by the time that it is to complete it.
    def lose(index)
      @uploads.last.parts.reject! { |part| index * @part == part.offset }
      false
    end

    private

    # A fault of the servers' own is the case's, but not a client that has gone.
    def guard(got)
      yield
    rescue IOError, SystemCallError
      nil
    rescue StandardError => e
      @wrong << e.full_message(highlight: false)
      got.say(500)
    end

    def say(got, point, record, headers = {})
      said = F::C.recorded(point, record, headers)
      got.say(200, said["headers"], JSON.generate(said["body"]["json"]))
    end

    def asked(role, got)
      n = @lock.synchronize { (@asked << role).count(role) }
      @says&.call(role, n, got)
    end

    def speak(got)
      form = got.headers["content-type"].to_s.start_with?("multipart/")
      typed = got.headers["content-type"].to_s.start_with?("application/json")
      text = form || typed ? got.read : ""
      sent = form ? form_of(text, got.headers["content-type"]) : text.empty? ? {} : JSON.parse(text)
      role, op, point, args = meant(got, sent)
      linked = role == "part" && kind["bytes"] == "link"
      return if asked(linked ? "ask" : role, got)
      return open(got, point) if role == "open"
      upload = @uploads.find { |one| !one.gone && args.values.any? { |value| value.to_s.match?(/\A#{one.id}(-|\z)/) } }
      return got.say(404, JSON_TYPE, '{"reason":"no such upload"}') if upload.nil?
      case role
      when "part" then take(got, point, args, upload, form ? [sent[op["bytes"]["field"]]] : got.to_enum(:each_piece))
      when "complete" then complete(got, op, point, args, upload)
      when "held" then say(got, point, upload.held.map { |part| listed(part) })
      else
        upload.gone = role == "abort"
        say(got, point, upload.record)
      end
    end

    def open(got, point)
      upload = @lock.synchronize do
        number = @uploads.length + 1
        @uploads << Upload.new("up-#{number}", U.record_of(@entity, @kase, number, nil), [], Digest::SHA256.new, false)
        @uploads.last
      end
      say(got, point, upload.record)
    end

    # The members of a form.
    def form_of(text, type)
      text.split("--#{type[/boundary="?([^";]+)/, 1]}".b)[1..-2].to_h do |part|
        head, body = part.split("\r\n\r\n".b, 2)
        file = head[/ filename="([^"]*)"/, 1]
        @names << [file, head[/^content-type: *(\S+)/i, 1]] unless file.nil?
        [head[/ name="([^"]*)"/, 1], body.delete_suffix("\r\n".b)]
      end
    end

    # The endpoint that a request is for: the one that asks for the most of what it is given.
    def meant(got, sent)
      ops = { "open" => { "op" => "create" }, "load" => { "op" => "load" } }.merge(@facts.slice(*U::ROLES))
      asks = ->(point) { (point["select"] || {})["exist"] || [] }
      ops.flat_map { |role, op| U.points_of(@entity, op).map { |point| [role, op, point, given(got, point, sent)] } }
        .select { |_, _, point, args| !args.nil? && asks.call(point).all? { |name| !args[name].nil? } }
        .max_by { |_, _, point, _| asks.call(point).length }
    end

    # What a request gives an endpoint, by the model's names, or nil where it is another's.
    def given(got, point, sent)
      path, query = got.path.split("?", 2)
      at = path.split("/").drop(1)
      parts = point["parts"] || []
      return nil unless got.method == point["method"] && at.length == parts.length &&
        parts.zip(at).all? { |part, one| part.start_with?("{") || part == one }
      named = parts.zip(at).select { |part, _| part.start_with?("{") }
      searched = URI.decode_www_form(query.to_s).to_h
      args, heads = %w[query header].map { |name| (point["args"] || {})[name] || [] }
      sent.merge(
        named.to_h { |part, one| [part[1..-2], URI.decode_www_form_component(one)] },
        args.to_h { |arg| [arg["name"], searched[arg["orig"] || arg["name"]]] },
        heads.to_h { |arg| [arg["name"], got.headers[(arg["orig"] || arg["name"]).downcase]] },
      ).compact
    end

    # Takes a part, or answers the link that its bytes are to go to.
    def take(got, point, args, upload, pieces)
      n = @lock.synchronize { @count += 1 }
      record = kind["complete"] || kind["apart"] ? { "id" => "part-#{n}" } : upload.record.dup
      U.texts_of((@facts["complete"] || {})["item"]).reject { |path| path.match?(/[{:]/) || path == "id" }
        .each { |path| H.place(record, path, "value-#{n}") }
      if kind["bytes"] == "link"
        fact = point["links"].find { |one| one["dir"] == "write" && @facts["part"]["bytes"]["slot"] == one["slot"] }
        path = "/parts/#{n}?sig=#{H.signature(n)}"
        @places[path] = [upload, args, record.dup]
        H.place(record, fact["url"], @far + path)
        H.place(record, fact["expires"], H.in_future(3600)) unless fact["expires"].nil?
        return say(got, point, record)
      end
      say(got, point, record, keep(args, upload, pieces, record))
    end

    def store(got)
      upload, args, record = @places[got.path]
      @lock.synchronize { @took << got }
      return if asked("part", got)
      got.say(200, keep(args, upload, got.to_enum(:each_piece), record))
    end

    # Holds what a request states of its bytes against them. Answers the headers that the
    # completion is to list.
    def keep(args, upload, pieces, record)
      sums = SUMS.transform_values(&:new)
      bytes = @size > SIZE ? nil : "".b
      size = pieces.sum do |piece|
        [upload.sum, *sums.values, *bytes].each { |to| to << piece }
        piece.bytesize
      end
      offset = bytes.nil? ? upload.parts.sum(&:size) : FILE.index(bytes)
      number = (@facts["part"]["first"] || 1) + (offset / @part)
      values = { "number" => number, "offset" => offset, "size" => size,
        "range" => "bytes #{offset}-#{offset + size - 1}/#{@size}" }
      sums.each { |name, sum| values.merge!(name => [sum.digest].pack("m0"), "#{name}:hex" => sum.hexdigest) }
      (@facts["part"]["fields"] || {}).select { |_, text| text.include?("{") }.each do |name, text|
        want = U.value_of(text, values, nil).to_s
        @wrong << "the #{name} of part #{number} is #{args[name]}, not #{want}" if want != args[name].to_s
      end
      item = (@facts["complete"] || {})["item"]
      tags = U.texts_of(item).select { |path| path.start_with?("header:") }.to_h { |path| [path[7..], "\"tag-#{number}\""] }
      at = ->(path) { path.start_with?("header:") ? tags[path[7..]] : U.value_of(path, values, record) }
      entry = item.nil? ? record : item.is_a?(String) ? at.call(item) : item.transform_values(&at)
      @lock.synchronize { upload.parts << Part.new(offset, size, bytes, record, entry) }
      tags
    end

    # The API lists its parts in records of its own, with their tags bare of quotes.
    def listed(part)
      entry = part.entry.is_a?(Hash) ? part.entry : { "tag" => part.entry }
      number = (@facts["part"]["first"] || 1) + (part.offset / @part)
      JSON.parse(JSON.generate({ "no" => number }.merge(entry)).gsub('\"', ""))
    end

    def complete(got, op, point, args, upload)
      parts = upload.held
      right = parts.sum(&:size) == @size && (op["list"].nil? || args[op["list"]] == parts.map(&:entry))
      return got.say(400, JSON_TYPE, '{"reason":"not every part is here"}') unless right
      made = { "title" => "finished" }
      say(got, point, op["entity"].nil? ? upload.record.merge(made) :
        made.merge(U.key_of(op["entity"])["field"] => "made-#{upload.id}"))
    end
  end

  CASES = []

  # A case needs plugins, or what the upload is to have, as `:held`, `:abort`, or a feature.
  # `file` is its length, with the size of its parts.
  def self.add(name, *needs, of: nil, file: [SIZE, PART], more: {}, &run)
    CASES << [name, needs, of, file, more, run]
  end

  add("each thing that holds a file goes as it is, in requests that state their length") do |dir, s|
    client = s.client
    F.sources(client, dir, FILE).each do |what, (make, _, length)|
      ent = s.opened(client)
      if length.nil?
        refused("binary_source_refused") { ent.send(make.call) }
        assert_equal [], s.roles, what
        next
      end
      ent.send(make.call)
      assert_equal [s.flow, [PART, PART, 600], true], [s.roles, s.sizes, FILE == s.file], what
      s.took.each do |got|
        bare(got, "accept-encoding", "content-length", "content-type")
        refute_nil got.length, what
      end
    end
  end

  # The size of the parts alone is the case's, so the one that the record states is its own.
  add("a stream of no size goes by the one that the upload's record states", "stream",
      more: { "size" => { "part" => PART, "total" => "bytes" } }) do |_, s|
    client = s.client
    ent = s.opened(client)
    ent.data_set(ent.data_get.merge("bytes" => SIZE))
    ent.send(client.binary.stream(F::Source.new(FILE)))
    assert_equal [s.flow, true], [s.roles, FILE == s.file]
  end

  add("a file of 64 MB goes in the memory of its parts, and in less where that holds none", of: %w[raw link],
      file: [F::HUGE, 4 << 20]) do |dir, s|
    F.huge_sources(s.client, dir).reject { |what, _| what == "a stream" }.each do |what, make|
      (what == "a path" ? [16 << 20, 1 << 20] : [16 << 20]).each do |buffer|
        ent = s.opened(s.client({}, {}, { "limit" => { "buffer" => buffer } }))
        grew = F.grown { ent.send(make.call) }
        assert_equal [s.flow(16), F.huge_sum], [s.roles, s.uploads.last.sum.hexdigest], what
        assert_operator grew, :<, (buffer == 1 << 20 ? F::MOST : 12 << 20), "#{what} with a buffer of #{buffer}"
      end
    end
  end

  add("a part that memory holds is read once, and a larger one each time it goes") do |_, s|
    [PART, PART - 1].each do |buffer|
      client = s.client({}, {}, { "limit" => { "buffer" => buffer } })
      source = client.binary.bytes(FILE)
      opens = []
      source.define_singleton_method(:open_at) do |ctx, at|
        opens << at
        super(ctx, at)
      end
      ent = s.opened(client)
      s.says = ->(role, n, got) { role == "part" && n == 2 && got.read && got.say(500) }
      ent.send(source)
      assert_equal [s.flow(4), true], [s.roles, FILE == s.file]
      assert_equal buffer == PART, opens.count(PART) < 2, opens
      next if buffer == PART || !H.has?("stream")
      ent = s.opened(client)
      refused("binary_source_refused") { ent.send(client.binary.stream(F::Source.new(FILE), { "size" => SIZE })) }
      assert_equal [], s.roles
    end
  end

  add("each part in a form has the name of the file and its type", of: %w[form]) do |dir, s|
    path = File.join(dir, "tape.wav")
    File.binwrite(path, FILE)
    type = { "type" => "audio/wav" }
    [PART, PART - 1].each do |buffer|
      client = s.client({}, {}, { "limit" => { "buffer" => buffer } })
      files = [client.binary.bytes(FILE, type.merge("name" => "tape.wav"))]
      files << client.binary.path(path, type) if H.has?("fs")
      files.each do |file|
        s.opened(client).send(file)
        assert_equal [["tape.wav", "audio/wav"]] * 3, s.names
      end
    end
  end

  add("a part goes again, alone, where its answer is lost, late or cut, as does a completion") do |_, s|
    client = s.client({ "idle" => 300 })
    late = ->(got) { got.read && got.gone? }
    faults = [["part", 2, ->(got) { got.lose(:answer) }], ["part", 2, late], ["part", 2, ->(got) { got.lose(:rest) }]]
    # What a storage says beside its headers is not read.
    faults.pop if s.kind["bytes"] == "link"
    faults += %i[answer rest].map { |what| ["complete", 1, ->(got) { got.lose(what) }] } if s.completes?
    faults.each do |role, nth, fault|
      ent = s.opened(client)
      s.says = ->(at, n, got) { [at, n] == [role, nth] && fault.call(got) && false }
      ent.send(FILE)
      again = role == "part" ? s.flow(4) : s.flow + [role]
      assert_equal [again, [PART, PART, 600], true], [s.roles, s.sizes, FILE == s.file]
      assert_equal SIZE, ent.token["offset"]
    end
  end

  add("a stream is read once, and a part of it that failed goes again", "stream") do |_, s|
    client = s.client
    ent = s.opened(client)
    s.says = ->(role, n, got) { role == "part" && [2, 4].include?(n) && got.read && got.say(503) }
    ent.send(client.binary.stream(F::Source.new(FILE), { "size" => SIZE }))
    assert_equal [s.flow(5), true], [s.roles, FILE == s.file]
    assert_equal [Digest::SHA256.digest(FILE)].pack("m0"), ent.token["sha256"]
  end

  add("of a stream, the last part alone goes again once the API has lost it", "stream", :held) do |_, s|
    client = s.client
    tape = -> { client.binary.stream(F::Source.new(FILE), { "size" => SIZE }) }
    ent = s.opened(client)
    s.says = ->(role, n, _) { role == "complete" && n == 1 && s.lose(2) }
    ent.send(tape.call)
    assert_equal [s.flow + %w[held part complete], true], [s.roles, FILE == s.file]
    ent = s.opened(client)
    s.says = ->(role, n, _) { role == "complete" && n == 1 && s.lose(1) }
    assert_equal 400, refused("binary_parts_incomplete", "stream") { ent.send(tape.call) }.status
    assert_equal s.flow + ["held"], s.roles
  end

  add("a stream is let go at each end of its upload, and where that is complete before", "stream") do |_, s|
    client = s.client
    from = nil
    tape = lambda do |bytes = FILE|
      from = F::Source.new(bytes, 1 << 20)
      client.binary.stream(from, { "size" => SIZE })
    end
    ent = s.opened(client)
    ent.send(FILE)
    ent.send(tape.call)
    assert from.ended?, "the upload is complete, and the stream is held"
    ent = s.opened(client)
    s.says = ->(role, _, got) { role == "part" && got.read && got.say(422) }
    assert_equal 422, H.refused { ent.send(tape.call) }.status
    assert from.ended?, "a part is refused, and the stream is held"
  end

  add("a source that breaks ends the upload by what broke it, and another goes on from there", "stream") do |_, s|
    client = s.client
    from = F::Source.new(FILE)
    given = 0
    from.define_singleton_method(:read) do |length|
      raise IOError, "the tape broke" if 1400 < (given += 700)
      super([length, 700].min)
    end
    ent = s.opened(client)
    err = refused("binary_source_refused") { ent.send(client.binary.stream(from, { "size" => SIZE })) }
    assert_equal ["the tape broke", true], [err.cause&.message, from.ended?]
    token = JSON.parse(JSON.generate(ent.token))
    assert_equal [["part"], PART], [s.roles, token["offset"]]
    s.fresh(client).resume(token).send(client.binary.stream(F::Source.new(FILE), { "size" => SIZE }))
    assert FILE == s.file
    ent = s.opened(client)
    short = client.binary.stream(F::Source.new(FILE, 1500), { "size" => SIZE })
    refused("binary_source_refused") { ent.send(short) }
    assert_equal ["part"], s.roles
  end

  add("progress names the part under way and counts whole parts, and a token fits it") do |_, s|
    first = U.facts_of(s.entity)["part"]["first"] || 1
    ent = s.opened(s.client)
    seen = []
    s.says = ->(role, n, got) { role == "part" && n == 2 && got.read && got.say(500) }
    ent.send(FILE, nil, { "progress" => lambda do |p|
      token = ent.token
      seen << [p["part"], p["attempt"], p["count"], p["total"], token["offset"], (token["parts"] || []).length]
    end })
    kept = ->(n) { s.kind["list"] ? n : 0 }
    parts = [[0, 1], [1, 1], [1, 2], [2, 2]].map { |n, attempt| [first + n, attempt, n * PART, SIZE, n * PART, kept.call(n)] }
    assert_equal parts, seen.reject { |one| one[0].nil? }
    assert_equal [nil, SIZE, SIZE, SIZE, kept.call(3)], seen.last.values_at(0, 2, 3, 4, 5)
  end

  add("a call given up on ends at once, and leaves a token to go on by") do |_, s|
    stop = false
    after = { "retry-after" => "20" }
    client = s.client
    ends = [["part", ->(got) { (stop = true) && got.gone? }, PART], ["part", ->(got) { got.say(503, after) }, PART]]
    ends += [503, 202].map { |status| ["complete", ->(got) { got.say(status, after) }, SIZE] } if s.completes?
    ends.each do |role, how, offset|
      stop = false
      ent = s.opened(client)
      nth = role == "part" ? 2 : 1
      s.says = ->(at, n, got) { [at, n] == [role, nth] && got.read && (how.call(got) || true) && (stop = true) }
      soon { refused("request_aborted") { ent.send(FILE, nil, { "signal" => -> { stop } }) } }
      assert_equal offset, ent.token["offset"]
      s.clear
      ent.send(FILE)
      assert_equal [s.flow(offset == PART ? 2 : 0), true], [s.roles, FILE == s.file]
    end
    ent = s.opened(client)
    refused("request_aborted") { ent.send(FILE, nil, { "signal" => -> { true } }) }
    assert_equal [], s.roles
  end

  add("the retry feature sends a part again by itself, which the upload does not count", :retry) do |dir, s|
    client = s.client({ "session" => { "attempts" => 1 } },
      { "retry" => { "active" => true, "delay" => { "min" => 1, "max" => 2 } } })
    F.sources(client, dir, FILE).each do |what, (make, _, length)|
      next if length.nil?
      ent = s.opened(client)
      s.says = ->(role, n, got) { role == "part" && n == 2 && got.read && got.say(503) }
      ent.send(make.call)
      assert_equal [s.flow(4), true], [s.roles, FILE == s.file], what
    end
  end

  add("what an upload leaves on its client and its calls does not grow with its parts", file: [SIZE, 100]) do |_, s|
    left = [3, 12].map do |count|
      outs = []
      client = F.hooked(s.client) { |stage, ctx| outs << F.sizes_of(ctx.out) if stage == "PreDone" }
      ent = s.opened(client)
      outs.clear
      s.size = 100 * count
      ent.send(FILE.byteslice(0, s.size))
      assert_equal count, s.sizes.length
      [outs[count - 1], F.sizes_of(client._binary, "binary")]
    end
    assert_equal left[0], left[1]
  end

  add("a plugin that an upload needs is named before any request, and no other is needed") do |_, s|
    needed = ["session-parts", *s.kind["plugins"]]
    %w[session-parts digest indirect].each do |name|
      client = s.client
      ent = s.opened(client)
      client._binary.plugins.delete(name)
      if needed.include?(name)
        refused("binary_feature_inactive", name) { ent.send(FILE) }
        assert_equal [], s.roles
      else
        ent.send(FILE)
        assert FILE == s.file
      end
    end
  end

  add("uploads of one client at once do not mix, and their tokens can be read") do |_, s|
    client = s.client
    ents = Array.new(4) { s.opened(client) }
    sends = ents.map { |ent| Thread.new { ent.send(FILE) } }
    while sends.any?(&:alive?)
      ents.each(&:token)
      sleep 0.001
    end
    sends.each(&:value)
    assert_equal [FILE] * 4, s.uploads.map { |upload| s.file(upload) }
    assert_equal [SIZE] * 4, ents.map { |ent| ent.token["offset"] }
  end

  # What the mock has in the slots of each record.
  def slots(client)
    client.features.find { |one| one.get_name == "test" }.slots
  end

  # And in the slot that an upload is for.
  def in_slot(client, ent, beside = "p1")
    entity, action = U.facts_of(ent.get_name)["slot"].values_at("entity", "action")
    id = entity.nil? || entity == ent.get_name ? ent.data_get[U.key_of(ent.get_name)["field"]] : beside
    slots(client).dig(entity || ent.get_name, id, action)
  end

  def tag_of(bytes)
    "\"#{Digest::SHA256.hexdigest(bytes)[0, 32]}\""
  end

  add("in test mode a stream goes in parts to the slot that its upload is for, beside another", "stream") do |_, s|
    client = s.offline(%w[p1 p2])
    files = [FILE, FILE.reverse]
    ents = %w[p1 p2].map { |id| s.opened(client, s.naming(id)) }
    ents.zip(files).map { |ent, file| Thread.new { ent.send(client.binary.stream(F::Source.new(file), { "size" => SIZE })) } }
      .each(&:value)
    assert_equal files.map { |file| tag_of(file) }, ents.zip(%w[p1 p2]).map { |ent, id| in_slot(client, ent, id)["etag"] }
  end

  add("in test mode a call of the same operations by hand is answered as any, and changes no upload") do |_, s|
    client = s.offline
    ent = s.opened(client, s.naming("p1"))
    U.facts_of(s.entity).values_at("part", "complete").compact.select { |op| op["op"] == "create" }.each do |op|
      other = op["entity"].nil? ? s.fresh(client) : client.public_send(op["accessor"])
      named = (op["fields"] || {}).reject { |_, path| path.include?("{") }
        .transform_values { |path| U.inside(ent.data_get, path) }
      given = H.needs(U.points_of(s.entity, op)[0])[1].merge(op["entity"].nil? ? ent.data_get : {}, named)
      given[op["list"]] = [] unless op["list"].nil?
      assert_same other, other.create(given)
    end
    assert_equal({}, slots(client))
    ent.send(FILE)
    assert_equal tag_of(FILE), in_slot(client, ent)["etag"]
  end

  add("in test mode an upload that is given up as the bytes of a part come is no file", :abort) do |_, s|
    client = s.offline
    ent = s.opened(client, s.naming("p1"))
    op, action = U.facts_of(s.entity)["abort"].values_at("op", "action")
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    sent = 0
    utility.fetcher = lambda do |ctx, url, fetchdef|
      if !fetchdef["body"].nil? && (fetchdef["transfer"] || {})["direction"] == "write" && (sent += 1) == 2
        other = s.fresh(client)
        other.data_set(ent.data_get)
        other.public_send(op, { "$action" => action }.compact)
      end
      inner.call(ctx, url, fetchdef)
    end
    refused("binary_session_expired") { ent.send(FILE) }
    assert_equal({}, slots(client))
  end

  LACKS = U::ACCESSOR.keys.none? { |entity| (U.facts_of(entity) || {})["dialect"] == "parts" } ?
    "this SDK declares no upload in parts" : nil

  # Every case on each upload, or the plugin that one lacks here.
  def self.cases
    uploads = U::ACCESSOR.keys.sort.select { |entity| (U.facts_of(entity) || {})["dialect"] == "parts" }
    uploads.flat_map do |entity|
      kind = U.kind_of(entity)
      lacks = ["session-parts", *kind["plugins"]].find { |name| !H.has?(name) }
      unless lacks.nil?
        next [["#{entity}: an upload is refused for the plugin that this SDK lacks", entity, [SIZE, PART], {}, lambda do |_, s|
          refused("binary_feature_inactive", lacks) { s.opened(s.client).send(FILE) }
          assert_equal [], s.roles
        end]]
      end
      CASES.select { |_, needs, of, *| (of.nil? || of.include?(kind["bytes"])) && needs.all? { |one| can?(kind, one) } }
        .map { |name, _, _, *rest| ["#{entity}: #{name}", entity, *rest] }
    end
  end

  def self.can?(kind, need)
    return H.has?(need) if need.is_a?(String)
    kind.key?(need.to_s) ? kind[need.to_s] : H.featured?(need.to_s)
  end
end

class ProjectNameBinaryPartsSessionTest < Minitest::Test
  include ProjectNameBinaryFar::Asserts
  include ProjectNameBinaryFarParts

  F.counted(self, "uploads in parts", LACKS, ProjectNameBinaryFarParts.cases.map do |name, entity, (size, part), more, run|
    kase = { "file" => { "size" => size, "part" => part } }.merge(more)
    [name, lambda do |dir|
      U.stating(entity, kase) do
        s = ProjectNameBinaryFarParts::World.new(entity, kase)
        instance_exec(dir, s, &run)
        assert_equal [], s.wrong
      ensure
        s&.close
      end
    end]
  end)
end
