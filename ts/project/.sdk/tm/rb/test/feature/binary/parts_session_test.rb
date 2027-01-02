# ProjectName SDK binary feature: a file that an entity sends in numbered parts
#
# What the shared cases cannot say: streams and files on a disk, requests on a socket, a call
# given up on, threads, memory, and what a program runs by hand in test mode. Every upload of
# this SDK goes to a server that is the API, and to one that is the storage of its links.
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

  # A request that the API was asked, by what it is for.
  Asked = Struct.new(:role, :path)

  # An upload that the API has open, with the digest of all that came for it.
  Upload = Struct.new(:id, :record, :parts, :sum, :gone) do
    # The last version of each part, in the order of the file.
    def held
      parts.reverse.uniq(&:offset).sort_by(&:offset)
    end
  end

  # One upload of the SDK, as the model states it, and the servers that take it.
  class World
    attr_reader :entity, :opening, :uploads, :wrong, :took, :names, :api, :far
    # The length of the file, and what answers the nth request of a kind in the usual
    # answer's place: "part" is the one that holds its bytes.
    attr_accessor :size, :says
    # What each part's record has beside its own, and an upload's in the answer to a kind.
    attr_accessor :more, :tells

    def initialize(entity, kase)
      @entity = entity
      @part = U.part_size(kase)
      @size = kase["file"]["size"]
      @opening = U.opening_of(entity, kase)
      @kase = kase
      @uploads = []
      @wrong = []
      @places = {}
      @count = 0
      @more = {}
      @tells = {}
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

    def facts
      U.facts_of(@entity)
    end

    def kind
      U.kind_of(@entity)
    end

    def completes?
      !facts["complete"].nil?
    end

    # The client's credential, but where a signer would refuse the parts.
    def client(binary = {}, features = {}, opts = {})
      unsigned = U::HASHES && (kind["bytes"] == "form" || opts.key?("limit"))
      F.client(@api, binary, features, unsigned ? { "auth" => { "active" => false } }.merge(opts) : H.credentialed(opts))
    end

    # The entities beside its own that an upload's file goes to, or is completed into.
    def beside
      facts.values_at("complete", "slot").map { |to| (to || {})["entity"] }.compact
    end

    # What names the record of each that an upload is for.
    def naming(id)
      beside.to_h { |name| ["#{name}_id", id] }
    end

    # A client in test mode, with records for a file to go to.
    def offline(ids = ["p1"], binary = {})
      ProjectNameSDK.test({ "entity" => beside.to_h { |name| [name, ids.to_h { |id| [id, {}] }] } },
        ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true }.merge(binary) } }))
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

    # Another entity that loads the last upload, by what the endpoint takes.
    def loaded(client)
      ent = fresh(client)
      match = U.arguments_for(@entity, "load").to_h { |name| [name, @opening[name]] }.compact
      ent.load(match.merge(U.key_of(@entity)["name"] => @uploads.last.id))
      clear
      ent
    end

    # The requests so far, but for those that ask for a link.
    def roles
      @asked.map(&:role) - ["ask"]
    end

    # Where the last request went.
    def last
      @asked.last.path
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
      n = @lock.synchronize { (@asked << Asked.new(role, got.path)).count { |one| role == one.role } }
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
      given_on(role, op, args)
      case role
      when "part" then take(got, point, args, upload, form ? [sent[op["bytes"]["field"]]] : got.to_enum(:each_piece))
      when "complete" then complete(got, op, point, args, upload)
      when "held" then say(got, point, upload.held.map { |part| listed(part) })
      when "load"
        # The record has what opened the upload, but not what the path says already.
        told = @opening.reject { |name, _| (point["parts"] || []).include?("{#{name}}") }
        say(got, point, told.merge(upload.record, @tells[role] || {}).compact)
      else
        upload.gone = true
        say(got, point, upload.record)
      end
    end

    # An operation has what opened the upload, where it takes that.
    def given_on(role, op, args)
      (op["args"] || U.arguments_for(@entity, role))
        .reject { |name| @opening[name].nil? || args[name].to_s == @opening[name].to_s }
        .each { |name| @wrong << "the #{name} of a #{role} is #{args[name].inspect}, not #{@opening[name]}" }
    end

    # Holds what the model's braces stand for in an operation against what it was given.
    def stated(role, op, args, values)
      (op["fields"] || {}).select { |_, text| text.include?("{") }.each do |name, text|
        want = U.value_of(text, values, nil).to_s
        @wrong << "the #{name} of a #{role} is #{args[name]}, not #{want}" if want != args[name].to_s
      end
    end

    def sums_of(sums)
      sums.flat_map { |name, sum| [[name, [sum.digest].pack("m0")], ["#{name}:hex", sum.hexdigest]] }.to_h
    end

    def open(got, point)
      upload = @lock.synchronize do
        id = "up-#{@uploads.length + 1}"
        @uploads << Upload.new(id, U.record_of(@entity, @kase, id, nil), [], Digest::SHA256.new, false)
        @uploads.last
      end
      say(got, point, upload.record.merge(@tells["open"] || {}))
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

    # The endpoint that a request is for: the one that asks for the most of what it is given,
    # and of a part before the plain load that it can share one with.
    def meant(got, sent)
      ops = facts.slice(*U::ROLES).merge("open" => { "op" => "create" }, "load" => { "op" => "load" })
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
      record = (kind["complete"] || kind["apart"] ? { "id" => "part-#{n}" } : upload.record).merge(@more)
      U.texts_of((facts["complete"] || {})["item"]).reject { |path| path.match?(/[{:]/) || path == "id" }
        .each { |path| H.place(record, path, "value-#{n}") }
      if kind["bytes"] == "link"
        fact = point["links"].find { |one| one["dir"] == "write" && facts["part"]["bytes"]["slot"] == one["slot"] }
        path = "/parts/#{n}?sig=#{H.signature(n)}"
        @places[path] = [upload, args, record.dup]
        H.place(record, fact["url"], @far + path)
        H.place(record, fact["expires"], H.in_future(3600)) unless fact["expires"].nil?
        H.place(record, fact["headers"], { "x-part" => "own-5Vd8Yq2m-#{n}" }) unless fact["headers"].nil?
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
      part, complete = facts.values_at("part", "complete")
      number = (part["first"] || 1) + (offset / @part)
      values = { "number" => number, "offset" => offset, "size" => size,
        "range" => "bytes #{offset}-#{offset + size - 1}/#{@size}" }.merge(sums_of(sums))
      stated("part", part, args, values)
      item = (complete || {})["item"]
      tags = U.texts_of(item).select { |path| path.start_with?("header:") }.to_h { |path| [path[7..], "\"tag-#{number}\""] }
      at = ->(path) { path.start_with?("header:") ? tags[path[7..]] : U.value_of(path, values, record) }
      entry = item.nil? ? record : item.is_a?(String) ? at.call(item) : item.transform_values(&at)
      @lock.synchronize { upload.parts << Part.new(offset, size, bytes, record, entry) }
      tags
    end

    # The API lists its parts in records of its own, with their tags bare of quotes, and
    # without what is null. It gives the number of each only where no completion lists them.
    def listed(part)
      number = (facts["part"]["first"] || 1) + (part.offset / @part)
      entry = !kind["list"] ? { "no" => number } : part.entry.is_a?(Hash) ? part.entry.compact : { "tag" => part.entry }
      JSON.parse(JSON.generate(entry).gsub('\"', ""))
    end

    def complete(got, op, point, args, upload)
      parts = upload.held
      right = parts.sum(&:size) == @size && (op["list"].nil? || args[op["list"]] == parts.map(&:entry))
      return got.say(400, JSON_TYPE, '{"reason":"not every part is here"}') unless right
      sums = SUMS.transform_values { |hash| parts.each_with_object(hash.new) { |part, sum| sum << part.bytes } } if @size <= SIZE
      stated("complete", op, args, { "size" => @size }.merge(sums_of(sums))) unless sums.nil?
      made = { "title" => "finished" }
      say(got, point, op["entity"].nil? ? upload.record.merge(made) :
        made.merge(U.key_of(op["entity"])["field"] => "made-#{upload.id}"))
    end
  end

  # A tape of a program's own, which gives no more than so much at a time.
  def tape(bytes, most = 700)
    from = F::Source.new(bytes)
    from.define_singleton_method(:read) { |length| super([length, most].min) }
    from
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

  # Only a form has no hash of its bytes, and only some signers ask for one.
  if U::HASHES
    add("a signature that holds a hash of the body refuses a part in a form before any request", :hmac, of: %w[form]) do |_, s|
      ent = s.opened(F.client(s.api, {}, { "hmac" => { "active" => true } }, H.credentialed))
      refused("hmac_body") { ent.send(FILE) }
      assert_equal [[], 0], [s.roles, ent.token["offset"]]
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
        # The collector can take a few earlier parts for held, as a stale word of a stack names them.
        assert_operator grew, :<, (buffer == 1 << 20 ? F::MOST : 24 << 20), "#{what} with a buffer of #{buffer}"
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

  add("a stream goes where its whole alone is over limit.buffer, and where its one part is not", "stream") do |_, s|
    [[PART, SIZE], [PART - 1, 600]].each do |buffer, size|
      client = s.client({}, {}, { "limit" => { "buffer" => buffer } })
      ent = s.opened(client)
      s.size = size
      ent.send(client.binary.stream(F::Source.new(FILE, size), { "size" => size }))
      assert FILE.byteslice(0, size) == s.file, size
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
      assert_equal [SIZE, digest_of(FILE)], ent.token.values_at("offset", "sha256")
    end
  end

  add("a stream is read once, and a part of it that failed goes again", "stream") do |_, s|
    client = s.client
    ent = s.opened(client)
    s.says = ->(role, n, got) { role == "part" && [2, 4].include?(n) && got.read && got.say(503) }
    ent.send(client.binary.stream(F::Source.new(FILE), { "size" => SIZE }))
    assert_equal [s.flow(5), true], [s.roles, FILE == s.file]
    assert_equal digest_of(FILE), ent.token["sha256"]
  end

  add("of a stream, the last part alone goes again once the API has lost it", "stream", :held) do |_, s|
    client = s.client
    tape = -> { client.binary.stream(F::Source.new(FILE), { "size" => SIZE }) }
    # Also after a completion that failed for now.
    [1, 2].each do |nth|
      ent = s.opened(client)
      s.says = ->(role, n, got) { role == "complete" && (n < nth ? got.read && got.say(500) : n == nth && s.lose(2)) }
      ent.send(tape.call)
      assert_equal [s.flow + ["complete"] * (nth - 1) + %w[held part complete], true], [s.roles, FILE == s.file]
    end
    ent = s.opened(client)
    s.says = ->(role, n, _) { role == "complete" && n == 1 && s.lose(1) }
    err = refused("binary_parts_incomplete", "stream") { ent.send(tape.call) }
    assert_equal [400, "request_status", 400], [err.status, err.cause&.code, err.cause&.status]
    assert_equal s.flow + ["held"], s.roles
  end

  add("a stream whose parts are all there is asked for its size alone, also where the completion failed",
      "stream", :complete) do |_, s|
    token = nil
    [{}, { "session" => { "attempts" => 1 } }, {}].each do |binary|
      client = s.client(binary)
      ent = token.nil? ? s.opened(client) : s.fresh(client).resume(token)
      s.clear
      s.says = ->(role, n, got) { role == "complete" && n == 1 && got.read && got.say(500) }
      tape = client.binary.stream(F::Source.new(FILE), { "size" => SIZE })
      binary.empty? ? ent.send(tape) : H.refused { ent.send(tape) }
      parts = token.nil? ? 3 : 0
      assert_equal [s.flow(parts) + (binary.empty? ? ["complete"] : []), true], [s.roles, FILE == s.file]
      token = ent.token
    end
  end

  add("a part that the API's list gives without what is null is not missing", :held, :list) do |_, s|
    s.more = { "kind" => "part", "until" => nil }
    ent = s.opened(s.client)
    s.says = ->(role, n, _) { role == "complete" && n == 1 && s.lose(1) }
    ent.send(FILE)
    assert_equal [s.flow + %w[held part complete], true], [s.roles, FILE == s.file]
  end

  add("a stream is let go at each end of its upload, and where that is complete before", "stream") do |_, s|
    client = s.client
    ent = s.opened(client)
    ent.send(FILE)
    from = tape(FILE)
    ent.send(client.binary.stream(from, { "size" => SIZE }))
    assert from.ended?, "the upload is complete, and the stream is held"
    ent = s.opened(client)
    s.says = ->(role, _, got) { role == "part" && got.read && got.say(422) }
    from = tape(FILE)
    assert_equal 422, H.refused { ent.send(client.binary.stream(from, { "size" => SIZE })) }.status
    assert from.ended?, "a part is refused, and the stream is held"
  end

  add("a stream sends no part before it is known to hold what it declares", "stream") do |_, s|
    client = s.client
    # A part goes once it is there whole, and the last one once the stream has ended.
    { "#{FILE}more" => %w[part part], FILE.byteslice(0, 2500) => %w[part part] }.each do |bytes, sent|
      ent = s.opened(client)
      refused("binary_source_refused") { ent.send(client.binary.stream(tape(bytes), { "size" => SIZE })) }
      assert_equal [sent, 2 * PART], [s.roles, ent.token["offset"]], bytes.bytesize
    end
    ent = s.opened(client)
    s.size = 0
    refused("binary_source_refused") { ent.send(client.binary.stream(tape(FILE), { "size" => 0 })) }
    assert_equal [], s.roles
  end

  add("a part that memory does not hold comes cut where its file breaks, and the upload has nothing of it") do |_, s|
    client = s.client({ "session" => { "attempts" => 1 } }, {}, { "limit" => { "buffer" => PART - 1 } })
    source = client.binary.bytes(FILE)
    source.define_singleton_method(:open_at) do |ctx, at|
      next super(ctx, at) if at.zero?
      Enumerator.new do |out|
        out << FILE.byteslice(at, 300)
        raise ctx.make_error("binary_source_refused", "The file cannot be read.")
      end
    end
    ent = s.opened(client)
    refused("binary_source_refused") { ent.send(source) }
    assert_equal [[PART], PART], [s.sizes, ent.token["offset"]]
    ent.send(FILE)
    assert_equal [[PART, PART, 600], true], [s.sizes, FILE == s.file]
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
    first = s.facts["part"]["first"] || 1
    ent = s.opened(s.client)
    seen = []
    tokens = []
    s.says = ->(role, n, got) { role == "part" && n == 2 && got.read && got.say(500) }
    ent.send(FILE, nil, { "progress" => lambda do |p|
      tokens << (token = ent.token)
      seen << [p["part"], p["attempt"], p["count"], p["total"], token["offset"], (token["parts"] || []).length]
    end })
    kept = ->(n) { s.kind["list"] ? n : 0 }
    parts = [[0, 1], [1, 1], [1, 2], [2, 2]].map { |n, attempt| [first + n, attempt, n * PART, SIZE, n * PART, kept.call(n)] }
    assert_equal parts, seen.reject { |one| one[0].nil? }
    assert_equal [nil, SIZE, SIZE, SIZE, kept.call(3)], seen.last.values_at(0, 2, 3, 4, 5)
    assert_equal seen.map(&:last), tokens.map { |token| (token["parts"] || []).length }
  end

  add("a token changes with no upload, and an upload with no token") do |_, s|
    client = s.client({ "session" => { "attempts" => 1 } })
    ent = s.opened(client)
    s.says = ->(role, n, got) { role == "part" && n == 3 && got.read && got.say(500) }
    H.refused { ent.send(FILE) }
    spoil = lambda do |token|
      (token["parts"] || []).each { |part| part.clear if part.is_a?(Hash) }.clear
      token["match"].clear
    end
    token = ent.token
    text = JSON.generate(token)
    given = JSON.parse(text)
    other = s.fresh(client).resume(given)
    [given, ent.token, other.token].each(&spoil)
    assert_equal [text, text], [ent, other].map { |one| JSON.generate(one.token) }
    [other, ent].each do |one|
      s.clear
      one.send(FILE)
      assert_equal [s.flow(1), true, text], [s.roles, FILE == s.file, JSON.generate(token)]
    end
  end

  add("what a hook does to the answer of a part that went changes nothing that the completion lists", :complete) do |_, s|
    told = []
    client = F.hooked(s.client) do |stage, ctx|
      told.each(&:clear).clear if stage == "PrePoint"
      told << ctx.result.resdata if stage == "PreDone" && ctx.result&.resdata.is_a?(Hash)
    end
    ent = s.opened(client)
    told.clear
    ent.send(FILE)
    assert_equal [s.flow, true], [s.roles, FILE == s.file]
  end

  add("explain has the last request of an upload and what ended one, and its control can serve again") do |_, s|
    control = { "explain" => {} }
    ent = s.opened(s.client)
    ent.send(FILE, nil, control)
    assert_equal ["explain"], control.keys
    assert control["explain"]["fetchdef"]["url"].end_with?(s.last), s.last
    ent = s.opened(s.client)
    s.says = ->(role, _, got) { role == "part" && got.read && got.say(403) }
    err = H.refused { ent.send(FILE, nil, control) }
    assert_equal err.message, control["explain"]["err"]["message"]
    assert_same ent, ent.create(s.opening, control)
  end

  add("an upload that has begun keeps the size of its parts, whatever the chunk of a later call",
      more: { "size" => { "max" => 5000 } }) do |_, s|
    ent = s.opened(s.client({ "session" => { "attempts" => 1 } }))
    s.says = ->(role, n, got) { role == "part" && n == 2 && got.read && got.say(500) }
    H.refused { ent.send(FILE, { "chunk" => PART }) }
    ent.send(FILE, { "chunk" => 700 })
    assert_equal [[PART, PART, 600], true], [s.sizes, FILE == s.file]
  end

  add("a completion that lists no part goes again alone once every part is there", :complete,
      more: { "session" => { "complete" => { "list" => nil, "item" => nil } } }) do |_, s|
    ent = s.opened(s.client({ "session" => { "attempts" => 1 } }))
    s.says = ->(role, n, got) { role == "complete" && n == 1 && got.read && got.say(500) }
    H.refused { ent.send(FILE) }
    ent.send(FILE)
    assert_equal [s.flow + ["complete"], true], [s.roles, FILE == s.file]
  end

  add("a completion that the API puts off until a date is asked for again then", :complete) do |_, s|
    ent = s.opened(s.client)
    s.says = lambda do |role, n, got|
      role == "complete" && n == 1 && got.read && got.say(202, { "retry-after" => (Time.now + 1).httpdate })
    end
    soon { ent.send(FILE) }
    assert_equal [s.flow + ["complete"], true], [s.roles, FILE == s.file]
  end

  add("a token of an upload that has every part sends none") do |_, s|
    client = s.client
    ent = s.opened(client)
    ent.send(FILE)
    other = s.fresh(client).resume(ent.token)
    s.clear
    other.send(FILE)
    assert_equal [s.flow(0), true], [s.roles, FILE == s.file]
  end

  add("the match of a token gives an entity its key and what found it, and its record the rest") do |_, s|
    client = s.client
    token = s.opened(client).token
    ent = s.fresh(client).resume(token)
    taken = U.operations(s.entity).flat_map do |op|
      (op["args"] || []) & U.points_of(s.entity, op).flat_map { |point| U.arguments_of(point) }.map { |arg| arg["name"] }
    end
    assert_equal token["match"].slice(U.key_of(s.entity)["name"], *taken), ent.match_get
    assert_equal token["match"], ent.data_get.slice(*token["match"].keys)
  end

  add("a token of an upload ends nothing at a link, and the refusal names the operation that does",
    "indirect") do |_, s|
    client = s.client
    token = s.opened(client).token
    op, action = (s.facts["abort"] || {}).values_at("op", "action")
    given = action.nil? ? "" : "{ \"$action\" => \"#{action}\" }"
    says = op.nil? ? "its API has no operation that gives it up" : "call its #{op}(#{given}) to give it up"
    refused("binary_resume_invalid", says) { client.binary.abort(token) }
  end

  add("a token names its upload, also where no operation takes the key") do |_, s|
    s.facts["part"] = s.facts["part"].reject { |name, _| %w[args fields].include?(name) }
    %w[complete abort held loads].each { |name| s.facts.delete(name) }
    client = s.client
    token = s.opened(client).token
    name = U.key_of(s.entity)["name"]
    assert_equal [s.uploads.last.id] * 2, [token["match"][name], s.fresh(client).resume(token).match_get[name]]
  end

  add("a call that fails leaves the upload as it was") do |_, s|
    ent = s.opened(s.client)
    s.says = ->(role, n, got) { role == "part" && 1 < n && got.read && got.say(422) }
    assert_equal 422, H.refused { ent.send(FILE) }.status
    token = ent.token
    s.clear
    s.says = ->(_role, _n, got) { got.read && got.say(422) }
    assert_equal 422, H.refused { ent.create(s.opening) }.status
    assert_equal [["open"], PART, token], [s.roles, token["offset"], ent.token]
    s.clear
    ent.send(FILE)
    assert_equal [s.flow(2), true], [s.roles, FILE == s.file]
  end

  add("an upload that is over, or has failed, leaves neither its contexts nor its file") do |dir, s|
    sources = F.sources(s.client, dir, FILE).reject { |_, (_, _, length)| length.nil? }
    # A part that memory does not hold is read from its file as it is sent.
    [PART, PART - 1].product(sources.to_a, [false, true]).each do |buffer, (what, (make, again, _)), fails|
      next unless again || buffer == PART
      client = s.client({ "session" => { "attempts" => 1 } }, {}, { "limit" => { "buffer" => buffer } })
      left = F.outliving?(client, make) do |file|
        ent = s.opened(client)
        s.says = fails ? ->(role, n, got) { role == "part" && 1 < n && got.read && got.say(422) } : nil
        fails ? H.refused { ent.send(file) } : ent.send(file)
      end
      refute left, "#{what}, by a buffer of #{buffer}#{fails ? ', that fails' : ''}"
    end
  end

  add("an upload that another entity loads goes on with what the path of that load has", :loads) do |_, s|
    client = s.client
    s.opened(client)
    # The record says nothing of what it was loaded by.
    s.tells = { "load" => U.arguments_for(s.entity, "load").to_h { |name| [name, nil] }.slice(*s.opening.keys) }
    ent = s.loaded(client)
    match = ent.match_get
    assert_equal match, s.fresh(client).resume(ent.token).match_get
    ent.send(FILE)
    assert_equal [s.flow, true, match], [s.roles, FILE == s.file, ent.match_get]
  end

  add("a size that the upload's record alone states is loaded once, before a part goes", "stream", :loads,
      more: { "size" => { "part" => PART, "total" => "bytes" } }) do |_, s|
    s.tells = { "load" => { "bytes" => SIZE } }
    client = s.client
    ent = s.opened(client)
    s.says = ->(role, n, got) { role == "part" && n == 1 && got.read && got.say(500) }
    ent.send(client.binary.stream(F::Source.new(FILE)))
    assert_equal [["load", *s.flow(4)], true], [s.roles, FILE == s.file]
  end

  add("a link is asked for with each part, whatever the upload's own record holds", :reads, :loads, of: %w[link]) do |_, s|
    part = s.facts["part"]
    own, = U.points_of(s.entity, { "op" => "load" })
    kept = own["links"]
    links = U.points_of(s.entity, part)[0]["links"]
    url, expires = links.find { |one| one["dir"] == "write" && part["bytes"]["slot"] == one["slot"] }.values_at("url", "expires")
    good = {}
    H.place(good, url, s.far + "/parts/none")
    H.place(good, expires, H.in_future(3600)) unless expires.nil?
    s.tells = { "open" => good }
    own["links"] = links
    args = { "args" => part["fields"].keys.to_h { |name| [name, { "load" => false }] } }
    bare = { "entity" => nil, "accessor" => nil, "args" => [*part["args"], U.key_of(s.entity)["name"]] }
    # The completion then lists each answer whole, but for its link.
    whole = { "part" => bare, "complete" => { "item" => nil } }
    U.stating(s.entity, args.merge("file" => { "part" => PART }, "session" => whole)) do
      s.opened(s.client).send(FILE)
      assert_equal [s.flow, 3, true], [s.roles, s.took.length, FILE == s.file]
    end
  ensure
    own["links"] = kept
  end

  add("no stage of a call shows what the link of a part states for itself", of: %w[link]) do |_, s|
    part = s.facts["part"]
    fact = U.points_of(s.entity, part)[0]["links"]
      .find { |one| one["dir"] == "write" && part["bytes"]["slot"] == one["slot"] }
    kept = fact.dup
    fact["headers"] = "own"
    client = s.client
    clean = client.get_utility.clean
    shown = []
    F.hooked(client) { |stage, ctx| shown << stage if JSON.generate(clean.call(ctx, ctx)).include?("own-5Vd8Yq2m") }
    s.opened(client).send(FILE)
    assert_equal [(1..3).map { |n| "own-5Vd8Yq2m-#{n}" }, []], [s.took.map { |got| got.headers["x-part"] }, shown]
  ensure
    fact.replace(kept)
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
      assert_equal [offset, digest_of(FILE.byteslice(0, offset))], ent.token.values_at("offset", "sha256")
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
    token = s.opened(s.client).token
    %w[session-parts digest indirect].each do |name|
      client = s.client
      ent = s.opened(client)
      client._binary.plugins.delete(name)
      unless needed.include?(name)
        ent.send(FILE)
        assert FILE == s.file
        next
      end
      calls = [-> { ent.send(FILE) }]
      calls += [-> { ent.token }, -> { s.fresh(client).resume(token) }] if name == "session-parts"
      calls.each { |call| refused("binary_feature_inactive", name, &call) }
      assert_equal [], s.roles
    end
  end

  add("a hash that the completion alone states needs its plugin before anything is loaded", "digest", :complete, :loads,
      more: { "session" => { "complete" => { "fields" => { "x-sum" => "{sha256}" } } },
              "size" => { "part" => "limits.part" } }) do |_, s|
    client = s.client
    ent = s.opened(client)
    ent.data_set(ent.data_get.reject { |name, _| name == "limits" })
    digest = client._binary.plugins.delete("digest")
    refused("binary_feature_inactive", "digest") { ent.send(FILE) }
    assert_equal [], s.roles
    client._binary.plugins["digest"] = digest
    ent.send(FILE)
    assert_equal [["load", *s.flow], true], [s.roles, FILE == s.file]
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

  def mock(client)
    client.features.find { |one| one.get_name == "test" }
  end

  # What the mock has in the slots of each record.
  def slots(client)
    mock(client).slots
  end

  # Runs what a case does as the nth request with a part's bytes comes, whose answer it can
  # give, and counts those requests.
  def meeting(client, nth)
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    count = [0]
    utility.fetcher = lambda do |ctx, url, fetchdef|
      part = !fetchdef["body"].nil? && (fetchdef["transfer"] || {})["direction"] == "write"
      (part && (count[0] += 1) == nth && yield) || inner.call(ctx, url, fetchdef)
    end
    count
  end

  def lost
    [nil, RuntimeError.new("the connection was lost")]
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

  # As a token has it.
  def digest_of(bytes)
    [Digest::SHA256.digest(bytes)].pack("m0")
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
    s.facts.values_at("part", "complete").compact.select { |op| op["op"] == "create" }.each do |op|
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
    op, action = s.facts["abort"].values_at("op", "action")
    meeting(client, 2) do
      other = s.fresh(client)
      other.data_set(ent.data_get)
      other.public_send(op, { "$action" => action }.compact)
      nil
    end
    refused("binary_session_expired") { ent.send(FILE) }
    assert_equal({}, slots(client))
  end

  add("in test mode a part that the mock has lost goes again, and no other", :held) do |_, s|
    client = s.offline
    ent = s.opened(client, s.naming("p1"))
    sent = meeting(client, 3) { mock(client).uploads.each_value { |parts| parts[1] = nil } && nil }
    ent.send(FILE)
    assert_equal [4, tag_of(FILE)], [sent[0], in_slot(client, ent)["etag"]]
  end

  add("in test mode an upload is its entity's, and another's with its key changes nothing of it") do |_, s|
    beside = (U::ACCESSOR.keys - [s.entity]).select { |name| (U.facts_of(name) || {})["dialect"] == "parts" }
    client = s.offline(["p1"], { "session" => { "attempts" => 1 } })
    ent = s.opened(client, s.naming("p1"))
    meeting(client, 2) { lost }
    H.refused { ent.send(FILE) }
    beside.each do |name|
      given = U.opening_of(name, { "file" => { "part" => PART } })
      client.public_send(U::ACCESSOR[name]).create(given.merge(U.key_of(name)["field"] => ent.data_get[U.key_of(s.entity)["field"]]))
    end
    ent.send(FILE)
    assert_equal tag_of(FILE), in_slot(client, ent)["etag"]
  end

  add("in test mode the answers of an upload are whole, whatever the network does to a file") do |_, s|
    client = ProjectNameSDK.test({
      "entity" => s.beside.to_h { |name| [name, { "p1" => {} }] }, "net" => { "body" => { "corrupt" => { "at" => 1 } } },
    }, ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true } } }))
    ent = s.opened(client, s.naming("p1"))
    ent.send(FILE)
    assert_equal tag_of(FILE), in_slot(client, ent)["etag"]
  end

  add("in test mode what a hook does to an answer changes no record of the mock") do |_, s|
    told = []
    client = F.hooked(s.offline) { |stage, ctx| told << ctx.result.resdata if stage == "PreDone" && !ctx.result.nil? }
    ent = s.opened(client, s.naming("p1"))
    ent.send(FILE)
    text = JSON.generate(mock(client).records)
    told.each { |one| one.clear if one.is_a?(Hash) }
    assert_equal text, JSON.generate(mock(client).records)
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
