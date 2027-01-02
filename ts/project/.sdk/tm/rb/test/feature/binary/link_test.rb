# ProjectName SDK binary feature: files that go by a link
#
# What the shared cases of a link cannot say: streams and files on a disk, real sockets,
# a call that is given up on, threads and hooks. One server is the API, whose answers
# hand the links out; one of another host is the storage that they lead to.
require_relative "link_support"

module ProjectNameBinaryLinkCases
  F = ProjectNameBinaryFar
  H = ProjectNameBinarySupport

  ALL = { "read" => [], "write" => [], "own" => [] }

  # A case needs plugins, or `:form`, `:end`, a feature, and `:again`: a link that is asked for
  # again, as a record's cannot be.
  def self.add(way, name, *needs, &run)
    ALL[way] << [name, needs, run]
  end

  RESUMES = %w[fs resume].freeze
  FEATURES = %i[audit idempotency metrics proxy retry secrets timeout].freeze
  # The headers of a request that carries a file.
  SENT = %w[accept-encoding content-length content-type transfer-encoding].freeze

  # Reads the file in each way that this SDK has, and says how many those are.
  def readings(far, dir)
    own = File.join(dir, "own.bin")
    piped = StringIO.new("".b)
    ways = { "bytes" => -> { far.bytes } }
    if H.has?("stream")
      whole = lambda do |reader|
        out = "".b
        reader.each { |chunk| out << chunk }
        out
      end
      ways["stream"] = -> { whole.call(far.stream) }
      ways["open"] = -> { whole.call(far.open) }
      ways["pipe"] = lambda do
        far.pipe(piped)
        piped.string
      end
    end
    if H.has?("fs")
      ways["save"] = lambda do
        far.save(own)
        File.binread(own)
      end
      ways["save_into"] = lambda do
        far.save_into(dir)
        File.binread(File.join(dir, "take.bin"))
      end
    end
    ways.each { |way, read| assert F::FILE == read.call, "#{way} gave another file" }
    ways.length
  end

  # Saves the slot's file, by a client of its own, where the save is cut short.
  def saved(s, dir, binary = {}, opts = {})
    path = File.join(dir, "own.bin")
    seen = []
    _, h = s.on(s.client(binary))
    h.save(path, { "overwrite" => true }.merge(opts), { "progress" => ->(p) { seen << p } })
    assert F::FILE == File.binread(path), "another file was saved"
    assert_equal F::SIZE, seen.last["count"]
    [s.asked.length, s.sigs, seen.last["attempt"]]
  end

  add("read", "each way of reading gives the file, and nothing of the client goes with it") do |dir, s|
    ent, h = s.on(s.client)
    held = JSON.generate(ent.data_get)
    assert_equal readings(h, dir), s.took.length
    s.took.each do |got|
      bare(got, "accept-encoding")
      assert_equal "identity", got.headers["accept-encoding"]
    end
    # Only a load answers the entity's own record.
    assert_equal s.ref.kind == "load", held != JSON.generate(ent.data_get)
    assert_equal [F::SIZE, "take.bin"], h.info.values_at("size", "name")
  end

  add("read", "a file of 64 MB is read in constant memory") do |dir, s|
    s.holds = lambda do |_, got|
      got.head(200, { "content-length" => F::HUGE })
      file = F.huge
      while (piece = file.read(65536))
        got.write(piece)
      end
      true
    end
    _, h = s.on(s.client)
    path = File.join(dir, "huge.bin")
    ways = {}
    ways["pipe"] = ->(hash) { h.pipe(->(chunk) { hash << chunk }) } if H.has?("stream")
    ways["save"] = ->(hash) { h.save(path) && hash.file(path) } if H.has?("fs")
    ways.each do |way, read|
      hash = Digest::SHA256.new
      grew = F.grown { read.call(hash) }
      assert_equal F.huge_sum, hash.hexdigest, way
      assert_operator grew, :<, F::MOST, way
    end
  end

  add("read", "a file cut short, one that stalls, and no answer at all") do |_, s|
    _, h = s.on(s.client({ "idle" => 100 }))
    s.holds = ->(_, got) { F.broken(got) }
    refused("binary_truncated") { h.bytes }
    s.holds = ->(_, got) { F.stalled(got) }
    assert_equal "idle", refused("timeout") { h.bytes }.timeout["kind"]
    s.states = ->(_) { { "url" => "http://localhost:1/files/take" } }
    _, h = s.on(s.client)
    assert_equal(-1, H.refused { h.bytes }.status)
  end

  add("read", "a save that breaks goes on by its link, from the bytes it has", *RESUMES) do |dir, s|
    s.holds = ->(n, got) { n == 1 && F.broken(got) }
    assert_equal [s.asks, "1,1", 2], saved(s, dir)
    bare(s.took[1], "accept-encoding", "range", "if-range")
    assert_equal ["bytes=1000-69999", F::ETAG], s.took[1].headers.values_at("range", "if-range")
  end

  add("read", "one that breaks past the end of its link goes on by another", *RESUMES, :again) do |dir, s|
    # A lifetime counts from the answer: the first is over once it is used.
    s.states = ->(_) { { "expires" => 1 } }
    s.holds = ->(n, got) { n == 1 && F.broken(got) }
    assert_equal [2, "1,2", 2], saved(s, dir)
    s.clear
    s.states = nil
    s.holds = ->(n, got) { n == 2 ? got.say(403) : n == 1 && F.broken(got) }
    assert_equal [2, "1,1,2", 3], saved(s, dir)
  end

  add("read", "one whose next link is refused too asks no further, and keeps what it has", *RESUMES) do |dir, s|
    s.holds = ->(n, got) { n > 1 ? got.say(403) : F.broken(got) }
    err = refused("binary_link_expired") { saved(s, dir, {}, { "keepPartial" => true }) }
    assert_equal [[2 * s.asks, 2 + s.asks], 403], [s.counts, err.status]
    assert_equal [1000, 1], [err.resume["offset"], Dir.children(dir).length]
  end

  add("read", "a kept part's token holds no link, and goes on in another client by a new one", *RESUMES) do |dir, s|
    s.holds = ->(_, got) { F.broken(got) }
    err = refused("binary_truncated") { saved(s, dir, { "attempts" => 1 }, { "keepPartial" => true }) }
    token = JSON.parse(JSON.generate(err.resume))
    refute_match(/sig|http/, JSON.generate(token))
    s.holds = nil
    s.clear
    assert_equal [s.asks, F::SIZE], [saved(s, dir, {}, { "resume" => token })[0], File.size(File.join(dir, "own.bin"))]
    assert_equal ["bytes=1000-69999"], s.took.map { |got| got.headers["range"] }
  end

  add("read", "a save that gives up the part that an earlier one kept takes its token along", *RESUMES) do |dir, s|
    s.holds = ->(_, got) { F.broken(got) }
    _, h = s.on(s.client({ "attempts" => 1 }))
    path = File.join(dir, "own.bin")
    refused("binary_truncated") { h.save(path, { "keepPartial" => true }) }
    token = h.token
    assert_equal [1000, 1], [token["offset"], Dir.children(dir).length]
    refused("binary_truncated") { h.save(path, { "resume" => token }) }
    assert_equal [nil, []], [h.token, Dir.children(dir)]
  end

  add("read", "a stream closed before its end lets its connection go", "stream") do |_, s|
    gone = Queue.new
    s.holds = ->(_, got) { gone << F.stalled(got) }
    _, h = s.on(s.client)
    h.stream.close
    assert gone.pop, "its connection is held"
  end

  add("read", "a redirect is followed with nothing of the client's, where hosts let it") do |_, s|
    s.holds = lambda do |_, got|
      !got.path.include?("/back") && got.say(302, { "location" => "#{s.api}/files/back" })
    end
    _, h = s.on(s.client)
    assert F::FILE == h.bytes
    assert_equal 2, s.took.length
    bare(s.took[1], "accept-encoding")
    s.holds = ->(_, got) { got.say(302, { "location" => s.far.sub("localhost", "0.0.0.0") + "/files/next" }) }
    refused("binary_redirect_refused") { h.bytes }
  end

  add("read", "a call given up on ends at once, wherever it is") do |_, s|
    gone = Queue.new
    stop = false
    phases = {
      "before the file's answer" => -> { s.holds = ->(_, got) { got.read && (stop = true) && gone << got.gone? } },
      "as the file comes" => lambda do
        s.holds = lambda do |_, got|
          F.broken(got)
          stop = true
          gone << got.gone?
        end
      end,
      "in a wait for the file" => lambda do
        s.holds = ->(_, got) { got.say(202, { "retry-after" => "15" }) && (stop = true) && gone << true }
      end,
      # A request to the API runs to its end, and the call goes no further.
      "as its link is asked for" => -> { s.hands = ->(_, got) { got.read && (stop = true) && got.say(500) } },
    }
    client = s.client
    phases.each do |where, phase|
      next if s.asks.zero? && where.include?("link")
      s.hands = s.holds = nil
      stop = false
      _, h = s.on(client)
      phase.call
      before = s.took.length
      soon { refused("request_aborted") { h.bytes(nil, { "signal" => -> { stop } }) } }
      assert gone.pop, "#{where}: its connection is held" unless where.include?("link")
      assert_equal before, s.took.length if where.include?("link")
    end
  end

  add("read", "a call that a hook gives up on sends no request for the file") do |_, s|
    stop = s.asks.zero?
    client = F.hooked(s.client) { |stage, _| stop = true if stage == "PreResponse" }
    _, h = s.on(client)
    refused("request_aborted") { h.bytes(nil, { "signal" => -> { stop } }) }
    assert_equal 0, s.took.length
  end

  add("read", "a call is one run of the pipeline, done after its file") do |_, s|
    stages = []
    _, h = s.on(F.hooked(s.client) { |stage, _| stages << "#{stage}:#{s.took.length}" })
    stages.clear
    h.bytes
    assert_equal %w[PrePoint:0 PreSpec:0 PreRequest:0 PreResponse:0 PreResult:1 PreDone:1], stages
  end

  # Says nothing of what it is by its name.
  OWN = "own-5Vd8Yq2mHj"

  # Runs a call, and names the stages that show what its link states for itself.
  def showing(s)
    client = s.client
    clean = client.get_utility.clean
    shown = []
    _, h = s.on(F.hooked(client) { |stage, ctx| shown << [stage, JSON.generate(clean.call(ctx, ctx))] })
    shown.clear
    yield h
    assert_includes shown.map(&:first), "PreResponse"
    shown.select { |_, text| text.include?(OWN) }.map(&:first)
  end

  # An entity's record that holds the link is its program's own, as it is.
  %w[read write].each do |way|
    add(way, "no stage of a call shows what its link states for itself") do |_, s|
      next if s.asks.zero?
      s.states = ->(_) { { "headers" => { "x-part" => OWN } } }
      call = ->(h) { way == "read" ? h.bytes : h.put(F::FILE) }
      assert_equal [], showing(s, &call)
      s.holds = ->(_, got) { got.read && got.say(500) }
      assert_equal [], showing(s) { |h| refused("binary_link_failed") { call.call(h) } }
      assert_equal [OWN] * 2, s.took.map { |got| got.headers["x-part"] }
    end
  end

  %w[read write].each do |way|
    add(way, "another place that an answer at a link names is a secret of the whole call, as the link is", :again) do |_, s|
      kept = "#{s.api}/files/#{H.signature("kept")}"
      s.holds = ->(n, got) { n == 1 && got.read && got.say(403, { "location" => kept }) }
      client = s.client
      said = []
      F.hooked(client) { |stage, ctx| said << client.get_utility.clean.call(ctx, "at #{kept}") if stage == "PreDone" }
      _, h = s.on(client)
      way == "read" ? h.bytes : h.put(F::FILE)
      refute_includes said.last, H.signature("kept")
    end

    add(way, "the link to another slot's file, beside this one's, is not taken for it") do |_, s|
      s.ref.point["links"] = [s.facts[0].merge("slot" => "another", "url" => "another.href"), *s.facts]
      _, h = s.on(s.client)
      way == "read" ? h.bytes : h.put(F::FILE)
      assert_equal ["/files/take"], s.took.map { |got| got.path.split("?")[0] }
    end

    add(way, "a link relative to its answer is sought from where a redirect took the request") do |_, s|
      # Net::HTTP is made to follow a redirect of a GET alone.
      next if s.asks.zero? || s.ref.point["method"] != "GET"
      s.hands = ->(n, got) { n == 1 && got.read && got.say(307, { "location" => "/record" }) }
      path = "files/take?sig=#{H.signature(1)}"
      s.states = ->(_) { { "url" => path } }
      _, h = s.on(s.client)
      way == "read" ? h.bytes : h.put(F::FILE)
      assert_equal [2, ["/#{path}"]], [s.asked.length, s.took.map(&:path)]
    end
  end

  %w[read write].each do |way|
    add(way, "a call is counted once, by a link, as the slot's own operation", :metrics, :audit) do |_, s|
      client = s.client({}, { "metrics" => { "active" => true }, "audit" => { "active" => true } })
      op = way == "read" ? "load" : %w[create update patch].find { |one| one == s.ref.op } || "update"
      _, h = s.on(client)
      metrics, records = H.record(client, "metrics"), H.record(client, "audit")["records"]
      before = metrics["ops"].keys
      count = records.length
      way == "read" ? h.bytes : h.put(F::FILE)
      key = "#{s.ref.entity}.#{op}#{s.ref.slot.empty? ? "" : ":#{s.ref.slot}"}"
      assert_equal [[key], count + 1], [metrics["ops"].keys - before, records.length]
      moved = { "read" => 0, "written" => 0 }.merge((way == "read" ? "read" : "written") => F::SIZE)
      assert_equal [1, 1, moved, { "link" => 1 }], metrics["ops"][key].values_at("count", "ok", "bytes", "via")
      assert_equal [s.ref.entity, op, "link", F::SIZE, "ok", 200],
        records.last.values_at("entity", "op", "via", "bytes", "outcome", "status")
    end

    add(way, "a refusal is told of in its own words, in whatever coding they come") do |_, s|
      words = "The signature does not fit."
      head = { "content-type" => "text/plain", "content-encoding" => "gzip" }
      # Text that is not coded as it says is told of by its status alone.
      [[Zlib.gzip(words), words], ["no gzip", "403"]].each do |sent, says|
        s.holds = ->(_, got) { got.read && got.say(403, head, sent) }
        _, h = s.on(s.client)
        refused("binary_link_expired", says) { way == "read" ? h.bytes : h.put(F::FILE) }
      end
    end

    add(way, "a call that is over, or has failed, leaves neither its context nor its file") do |dir, s|
      none = -> {}
      calls = { "bytes()" => [none, ->(h, _) { h.bytes }] }
      calls["stream()"] = [none, ->(h, _) { h.stream.each { |_| nil } }] if H.has?("stream")
      if way == "write"
        calls = F.sources(s.client, dir).transform_values { |(make, _, _)| [make, ->(h, file) { h.put(file) }] }
      end
      calls.to_a.product([false, true]).each do |(what, (make, run)), fails|
        s.holds = fails ? ->(_, got) { got.read && got.say(500) } : nil
        client = s.client
        left = F.outliving?(client, make) do |file|
          _, h = s.on(client)
          fails ? refused("binary_link_failed") { run.call(h, file) } : run.call(h, file)
        end
        refute left, "#{what}#{fails ? ' that fails' : ''}"
        next if way == "read" || fails
        left = F.outliving?(client, make, []) { |file| s.on(client)[1].put(file) }
        refute left, "#{what}, where a hook keeps the context"
      end
    end
  end

  add("write", "a call for a link is filed as what writes the slot, or as what stands for it") do |_, s|
    ent, = s.on(s.client)
    filed = [%w[patch update], [nil, "create"], [nil, "load"]].map do |write, op|
      slot = { "write" => write, "link" => { "write" => { "op" => op, "action" => "x" } } }
      ProjectNameBinaryHandle.new(ent, { "take" => slot }, "take").send(:linked, "write")["filed"]
    end
    assert_equal(%w[patch create update].map { |op| { "op" => op, "action" => "take" } }, filed)
  end

  add("write", "a write lets go of its file as it ends, before any collection") do |_, s|
    [false, true].each do |fails|
      s.holds = fails ? ->(_, got) { got.read && got.say(500) } : nil
      ctxs = []
      _, h = s.on(F.hooked(s.client) { |_, ctx| ctxs << ctx })
      fails ? refused("binary_link_failed") { h.put(F::FILE) } : h.put(F::FILE)
      moves = ctxs.map { |ctx| ProjectNameUtilities.call_transfer(ctx) }.compact.uniq
      assert_equal [nil], moves.map { |transfer| transfer["source"] }
    end
  end

  add("write", "no stage of a call shows the form that its link states", :form) do |_, s|
    next if s.asks.zero?
    s.states = ->(_) { { "fields" => { "part" => OWN } } }
    assert_equal [], showing(s) { |h| h.put(F::FILE) }
    assert_includes s.took[0].body, OWN
  end

  add("read", "a wrapper that adds a header to each request fails every leg") do |_, s|
    client = s.client
    _, h = s.on(client)
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    utility.fetcher = lambda do |ctx, url, fetchdef|
      inner.call(ctx, url, fetchdef.merge("headers" => fetchdef["headers"].merge("x-trace" => "t1")))
    end
    refused("binary_link_refused") { h.bytes }
    assert_equal 0, s.took.length
  end

  add("read", "the deadline of the timeout feature holds the request for a link, and not the file's", :timeout) do |_, s|
    client = s.client({}, { "timeout" => { "active" => true, "ms" => 300 } })
    s.holds = ->(_, _) { sleep(0.5) && false }
    assert F::FILE == s.on(client)[1].bytes
    next if s.asks.zero?
    s.clear
    s.hands = ->(_, _) { sleep(0.5) && false }
    _, h = s.on(client)
    refused("timeout") { h.bytes }
    sleep 0.3
    assert_equal 0, s.took.length
  end

  add("read", "calls of one client at once take a link each", :again) do |_, s|
    client = s.client
    files = Array.new(8) { s.on(client)[1] }.map { |h| Thread.new { h.bytes } }.map(&:value)
    assert files.all? { |file| F::FILE == file }, "a call read another file"
    assert_equal (1..8).map(&:to_s), s.sigs.split(",").sort
  end

  add("read", "what a wrapper of a program's own sends once its call is over is as bare") do |_, s|
    client = s.client
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    late = nil
    utility.fetcher = lambda do |ctx, url, fetchdef|
      next inner.call(ctx, url, fetchdef) unless url.start_with?(s.far)
      late = -> { inner.call(ctx, url, fetchdef) }
      [nil, RuntimeError.new("given up")]
    end
    _, h = s.on(client)
    assert_includes H.refused { h.bytes }.message, "given up"
    res, = late.call
    res["stream"]&.close
    assert_equal 1, s.took.length
    bare(s.took[0], "accept-encoding")
  end

  %w[read write].each do |way|
    add(way, "a link asked for again goes under a key of its own", :again, :idempotency) do |_, s|
      s.holds = ->(n, got) { n == 1 && got.say(403) }
      keyed = s.ref.point["method"] != "GET"
      [nil, "mine"].product(%w[idempotency-key x-once]).each do |key, name|
        next if key.nil? && !keyed
        client = s.client({}, { "idempotency" => { "active" => true, "header" => name } })
        _, h = s.on(client)
        s.clear
        ctrl = { "headers" => { name => key }.compact }
        way == "write" ? h.put(F::FILE, {}, ctrl) : assert(F::FILE == h.bytes(nil, ctrl))
        sent = s.asked.map { |got| got.headers[name] }
        assert_equal [2, 2], [sent.length, sent.uniq.length], sent.inspect
        assert sent.none? { |one| one.to_s.empty? || one.include?(",") }, sent.inspect
        assert_equal sent.last, H.record(client, "idempotency")["last"] if keyed
        s.took.each { |got| bare(got, "accept-encoding", "content-length", "content-type") }
      end
    end
  end

  add("read", "a file that is not ready is waited for as long as it says, where nothing limits that") do |_, s|
    came = []
    s.holds = lambda do |n, got|
      came << Process.clock_gettime(Process::CLOCK_MONOTONIC)
      n == 1 && got.say(202, { "retry-after" => "1" })
    end
    assert F::FILE == s.on(s.client({ "idle" => 0 }))[1].bytes
    assert_operator came[1] - came[0], :>, 0.9
  end

  add("read", "a refusal that says when to ask again is no file that is not ready") do |_, s|
    s.holds = ->(_, got) { got.read && got.say(503, { "retry-after" => "0" }) }
    _, h = s.on(s.client)
    assert_equal 503, refused("binary_link_failed") { h.bytes }.status
    assert_equal [s.asks, 1], s.counts
  end

  add("read", "a file that is to be ready at a time is asked for again then") do |_, s|
    s.holds = ->(n, got) { n == 1 && got.say(202, { "retry-after" => (Time.now + 1).httpdate }) }
    soon { assert F::FILE == s.on(s.client)[1].bytes }
    assert_equal "1,1", s.sigs
  end

  add("read", "a file is asked for uncoded, unless the client leaves that to the storage") do |_, s|
    { "identity" => {}, nil => { "identity" => false } }.each do |coding, opts|
      _, h = s.on(s.client(opts))
      s.clear
      assert F::FILE == h.bytes
      assert_equal [coding], s.took.map { |got| got.headers["accept-encoding"] }
    end
  end

  add("read", "a link at the API is asked with the headers of the call and the client's own") do |_, s|
    s.states = ->(n) { { "url" => "/files/take?sig=#{H.signature(n)}" } }
    _, h = s.on(s.client)
    mine = { "Accept" => "audio/wav", "x-call" => "c1" }
    assert F::FILE == h.bytes(nil, { "headers" => mine })
    assert_equal ["audio/wav", "c1", H::CANARY], s.took[0].headers.values_at("accept", "x-call", "x-canary")
    assert_equal({ "Accept" => "audio/wav", "x-call" => "c1" }, mine)
  end

  add("read", "a link that a header states is asked for again in that header", :again) do |_, s|
    s.facts[0]["url"] = "header:x-take"
    s.holds = ->(n, got) { n == 1 && got.say(403) }
    assert F::FILE == s.on(s.client)[1].bytes
    assert_equal "1,2", s.sigs
  end

  add("read", "each header that a link needs can have a place of its own in the answer") do |_, s|
    s.facts[0]["headers"] = { "X-Way" => "link.method" }
    s.states = ->(_) { { "method" => "GET" } }
    assert F::FILE == s.on(s.client)[1].bytes
    assert_equal "GET", s.took[0].headers["x-way"]
  end

  add("read", "an operation that goes without a key is asked again without one", :again) do |_, s|
    s.holds = ->(n, got) { n == 1 && got.say(403) }
    assert F::FILE == s.on(s.client)[1].bytes
    first, again = s.asked.map { |got| got.headers.keys.sort }
    assert_equal first, again
  end

  add("read", "an answer that is a list hands out the link of its first record, and an empty one none",
    :again) do |_, s|
    client = s.client
    many = 2
    utility = client.get_root_ctx.utility
    inner = utility.transform_response
    utility.transform_response = ->(ctx) { ctx.result.resdata = [inner.call(ctx)] * many }
    _, h = s.on(client)
    assert F::FILE == h.bytes
    many = 0
    refused("binary_link_missing") { h.bytes }
  end

  add("read", "an action is asked for its link, whatever its entity holds", :again) do |_, s|
    ent, h = s.on(s.client)
    url = "#{s.far}/files/take?sig=#{H.signature(9)}"
    ent.data_set(ent.data_get.merge("link" => { "href" => url, "until" => "2999-01-01T00:00:00Z" }))
    assert F::FILE == h.bytes
    assert_equal [s.ref.kind == "load" ? 0 : 1, 1], s.counts
  end

  add("read", "an answer that is not read is let go, whatever the transport leaves open", :again) do |_, s|
    stop = false
    gives_up = false
    client = s.client
    bodies = F.left(client, s.far, "") { stop = gives_up }
    long = "x" * 200000
    s.holds = ->(n, got) { n == 1 ? got.say(202, { "retry-after" => "0" }, long) : n == 2 && got.say(403, {}, long) }
    _, h = s.on(client)
    assert F::FILE == h.bytes(nil, { "signal" => -> { stop } })
    assert_equal "1,1,2", s.sigs
    gives_up = true
    refused("request_aborted") { h.bytes(nil, { "signal" => -> { stop } }) }
    assert_equal [true] * 4, bodies.map(&:ended?)
  end

  add("read", "a digest in a form that is none counts as no digest", "digest") do |_, s|
    s.facts[0]["digest"] = "link.sum"
    sum = nil
    s.states = ->(_) { { "digest" => sum } }
    ["z" * 64, "-" * 43, "sha-256=:#{"z" * 64}:"].each do |none|
      sum = none
      assert F::FILE == s.on(s.client)[1].bytes, none
    end
    sum = "0" * 64
    refused("binary_digest_mismatch") { s.on(s.client)[1].bytes }
  end

  add("read", "a refusal of the credential that a link states for itself refreshes no token", :secrets) do |_, s|
    client = s.client({}, { "secrets" => { "active" => true, "exchange" => {
      "active" => true, "url" => "#{s.api}/token", "statuses" => [401] } } }, { "refresh" => "cred-w8Vz4Cs6" })
    s.hands = lambda do |_, got|
      json = { "content-type" => "application/json" }
      got.path == "/token" && got.read && got.say(200, json, JSON.generate("access_token" => H::SECRETS[2]))
    end
    # Where the client's own credential goes, a link's may as well, but not in a header that the client signs.
    client.direct({ "path" => "/take" })
    ours = /#{[H::BASIC, *H::SECRETS.first(2)].join("|")}/
    signed = (H::CONFIG["schemes"] || []).map { |one| one.dig("hmac", "header") }
    headers = s.asked[0].headers.select { |name, value| !signed.include?(name) && value.match?(ours) }
      .transform_values { |value| value.gsub(ours, "cred-x9Kd2Lm5") }
    next if headers.empty?
    s.states = ->(n) { { "url" => "#{s.api}/files/take?sig=#{H.signature(n)}", "headers" => headers } }
    s.holds = ->(_, got) { got.say(401) }
    _, h = s.on(client)
    s.clear
    refused("binary_link_expired") { h.bytes }
    assert_equal [0, 1 + s.asks], [s.asked.count { |got| got.path == "/token" }, s.took.length]
    s.took.each { |got| assert_equal headers, got.headers.slice(*headers.keys) }
  end

  add("read", "of an operation's endpoints, the one that states the link is asked", :again) do |_, s|
    op = H::CONFIG.dig("entity", s.ref.entity, "op", s.ref.op)
    points = op["points"]
    op["points"] = [s.ref.point.reject { |name, _| name == "links" }, s.ref.point]
    assert F::FILE == s.on(s.client)[1].bytes
  ensure
    op["points"] = points
  end

  add("read", "a proxy is sent its own header with a request at a link, and nothing else", :proxy) do |_, s|
    hop = F::Server.new { |got| s.pass(got) }
    _, h = s.on(s.client({}, { "proxy" => { "active" => true, "url" => "http://puser:pw-e2Hc7Dv5@127.0.0.1:#{hop.port}" } }))
    assert F::FILE == h.bytes
    bare(s.took[0], "accept-encoding", "proxy-authorization")
    refute_nil s.took[0].headers["proxy-authorization"]
  ensure
    hop&.close
  end

  add("read", "in test mode a cut falls in the file, not in the answer that its link came in, and it goes on",
      *RESUMES) do |dir, s|
    path = File.join(dir, "own.bin")
    seen = []
    _, h = s.on(s.offline({ "body" => { "cut" => { "after" => 1000 } } }))
    h.save(path, nil, { "progress" => ->(p) { seen << p["attempt"] } })
    assert F::FILE == File.binread(path)
    assert_equal 2, seen.last
  end

  add("read", "in test mode the slot is read by a link to no real host, signed for it alone") do |_, s|
    client = s.offline
    _, h = s.on(client)
    assert F::FILE == h.bytes
    link = h.link("read")
    assert_match(%r{\.invalid/}, link["url"])
    assert_equal ["GET", true], [link["method"], link.key?("expires")]
    assert F::FILE == client.binary.link(link["url"]).bytes
    [["/p1/", "/p2/"], ["expires=", "expires=9"]].each do |was, now|
      other = client.binary.link(link["url"].sub(was, now))
      assert_equal 403, refused("binary_link_expired") { other.bytes }.status
    end
    assert_equal [0, 0], s.counts
  end

  add("read", "in test mode a link ends as a real one does, and its end is worded as the model names it") do |_, s|
    client = s.offline
    { "link.until" => String, "link.expires_in" => Integer }.each do |path, kind|
      s.facts[0]["expires"] = path
      got = client.public_send(s.ref.accessor).public_send(s.ref.op, H.needs(s.ref.point)[1].merge("id" => "p1"))
      link = (got.is_a?(Array) ? got[0] : got).data_get["link"]
      assert_kind_of kind, link[path.split(".")[1]], path
    end
    s.facts[0]["expires"] = "link.until"
    _, h = s.on(client)
    url = h.link("read")["url"]
    mock = ProjectNameTestFeature
    clock = mock.method(:now_ms)
    mock.define_singleton_method(:now_ms) { clock.call + 86_400_000 }
    assert_equal 403, refused("binary_link_expired") { client.binary.link(url).bytes }.status
    s.asks.zero? ? refused("binary_link_expired") { h.bytes } : assert(F::FILE == h.bytes)
  ensure
    mock&.define_singleton_method(:now_ms, clock)
  end

  add("read", "in test mode a link comes in a header where the model names one") do |_, s|
    next if s.asks.zero?
    s.facts[0]["url"] = "header:X-Take"
    _, h = s.on(s.offline)
    assert F::FILE == h.bytes
  end

  add("write", "each thing that holds a file is sent as it is, with its length") do |dir, s|
    client = s.client
    ent, h = s.on(client)
    F.sources(client, dir).each do |what, (make, _, length)|
      assert_same ent, h.put(make.call), what
      got = s.took.last
      assert_equal ["PUT", length], [got.method, got.length], what
      assert F::FILE == got.body, "#{what}: another file came"
      bare(got, *SENT)
      assert_equal [F::SIZE, F::ETAG, 200], h.info.values_at("size", "etag", "status"), what
    end
    ["h\u00e9llo", ""].each do |text|
      h.put(text)
      assert_equal [text.b, text.bytesize], [s.took.last.body, s.took.last.length]
    end
  end

  add("write", "a file of 64 MB is sent in constant memory") do |dir, s|
    hash = nil
    s.holds = lambda do |_, got|
      hash = Digest::SHA256.new
      got.each_piece { |piece| hash << piece }
      got.say
    end
    client = s.client
    _, h = s.on(client)
    F.huge_sources(client, dir).each do |what, make|
      source = make.call
      grew = F.grown { h.put(source) }
      assert_equal F.huge_sum, hash.hexdigest, what
      assert_operator grew, :<, F::MOST, what
    end
  end

  add("write", "what is no file, or cannot be sent, is refused before a link is asked for") do |_, s|
    client = s.client
    _, h = s.on(client)
    [nil, 7, {}].each { |source| refused("binary_source_refused") { h.put(source) } }
    refused("binary_link_refused") { h.put(F::FILE, { "digest" => "sha-256" }) }
    if H.has?("stream")
      spent = client.binary.stream(F::Source.new(F::FILE))
      spent.open(client.get_root_ctx)
      refused("binary_source_spent") { h.put(spent) }
    end
    assert_equal [0, 0], s.counts
  end

  add("write", "a link that is refused is asked for again, with what can be sent again") do |dir, s|
    client = s.client
    s.holds = ->(n, got) { n == 1 && got.read && got.say(403) }
    F.sources(client, dir).each do |what, (make, again, _)|
      _, h = s.on(client)
      s.clear
      seen = []
      put = -> { h.put(make.call, nil, { "progress" => ->(p) { seen << p } }) }
      if !again || s.asks.zero?
        assert_equal [403, 1], [refused("binary_link_expired", &put).status, s.took.length], what
        next
      end
      put.call
      assert_equal "1,2", s.sigs, what
      assert s.took.all? { |got| F::FILE == got.body }, what
      assert_equal [2, F::SIZE, "write"], seen.last.values_at("attempt", "count", "direction"), what
    end
  end

  add("write", "a source that fails, or is not as long as it says, ends the call by its own error", "stream") do |_, s|
    client = s.client
    _, h = s.on(client)
    whole = Queue.new
    s.holds = ->(_, got) { whole << got.whole? }
    fails = F::Source.new(F::FILE.byteslice(0, 9))
    fails.define_singleton_method(:read) { |*args| super(*args) || raise(IOError, "the disk is gone") }
    {
      "failed while it was sent" => [fails, {}],
      "gave 70000 of the 70009" => [F::Source.new(F::FILE), { "size" => F::SIZE + 9 }],
      "more" => [F::Source.new(F::FILE), { "size" => F::SIZE - 9 }],
    }.each do |says, (from, opts)|
      assert_equal(-1, refused("binary_source_refused", says) { h.put(client.binary.stream(from, opts)) }.status)
      assert from.ended?, "#{says}: the stream is held"
      assert_equal false, whole.pop, "#{says}: the far end has a whole request"
    end
  end

  add("write", "a stream that declares no bytes and gives some is not sent to the link", "stream") do |_, s|
    client = s.client
    from = F::Source.new(F::FILE, 9)
    refused("binary_source_refused") { s.on(client)[1].put(client.binary.stream(from, { "size" => 0 })) }
    assert_equal [true, []], [from.ended?, s.took]
  end

  add("write", "a file that holds no bytes is opened again for each leg, and goes only while it holds none", "fs", :again) do |dir, s|
    path = File.join(dir, "take.wav")
    client = s.client
    File.binwrite(path, "")
    s.holds = ->(n, got) { n == 1 && got.say(403) }
    s.on(client)[1].put(client.binary.path(path))
    assert_equal [[0, ""]] * 2, s.took.map { |got| [got.length, got.read] }
    s.clear
    s.holds = ->(_, got) { File.binwrite(path, "a take") && got.say(403) }
    refused("binary_source_refused", "changed size") { s.on(client)[1].put(client.binary.path(path)) }
    assert_equal 1, s.took.length
  end

  add("write", "a source that fails says why, whatever the transport says", "stream") do |_, s|
    fetch = lambda do |url, fetchdef|
      res, err = ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef)
      [res, err.nil? ? nil : RuntimeError.new("the pipe broke")]
    end
    client = s.client({}, {}, { "system" => { "fetch" => fetch } })
    fails = F::Source.new(F::FILE, 1 << 20)
    fails.define_singleton_method(:read) { |*args| @at > 200000 ? raise(IOError, "the disk is gone") : super(*args) }
    refused("binary_source_refused", "failed while it was sent") { s.on(client)[1].put(client.binary.stream(fails)) }
  end

  add("write", "a bare stream that fails, or is given up on, as it is read sends nothing") do |_, s|
    _, h = s.on(s.client)
    fails = F::Source.new(F::FILE)
    fails.define_singleton_method(:read) { |*args| super(*args) || raise(IOError, "the disk is gone") }
    assert_equal "the disk is gone", assert_raises(IOError) { h.put(fails) }.message
    from = F::Source.new(F::FILE, 1 << 20)
    reads = 0
    from.define_singleton_method(:read) { |*args| (reads += 1) && super(*args) }
    refused("request_aborted") { h.put(from, nil, { "signal" => -> { reads.positive? } }) }
    assert_equal [1, true, [0, 0]], [reads, from.ended?, s.counts]
  end

  add("write", "the answer to a file is let go, whatever the transport leaves open") do |_, s|
    client = s.client
    bodies = F.left(client, s.far)
    s.on(client)[1].put(F::FILE)
    assert_equal [true], bodies.map(&:ended?)
  end

  add("write", "a link at the API is asked for no type, and its own header stands for the client's of that name") do |_, s|
    s.facts[0]["media"] = "audio/x-take"
    s.states = ->(n) { { "url" => "/files/take?sig=#{H.signature(n)}", "headers" => { "x-tag" => "link" } } }
    sent = nil
    fetch = lambda do |url, fetchdef|
      sent = fetchdef["headers"] if url.include?("/files/")
      ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef)
    end
    client = s.client({}, {}, { "system" => { "fetch" => fetch }, "headers" => { "X-Tag" => "client" } })
    s.on(client)[1].put(F::FILE)
    named = ->(name) { sent.select { |key, _| name == key.downcase }.values }
    assert_equal [["link"], ["audio/x-take"]], [named.call("x-tag"), named.call("content-type")]
    refute_includes named.call("accept"), "audio/x-take"
  end

  add("write", "a stream is let go at each end of its call", "stream") do |_, s|
    stop = false
    ends = {
      "binary_link_refused" => -> { s.states = ->(_) { { "method" => "GET" } } },
      "binary_link_failed" => -> { s.holds = ->(_, got) { got.say(500) } },
      "request_status" => -> { s.hands = ->(_, got) { got.say(500) } },
      "request_aborted" => -> { s.holds = ->(_, _) { (stop = true) && nil } },
    }
    ends.each do |code, begin_|
      next if code == "request_status" && s.asks.zero?
      s.states = s.hands = s.holds = nil
      stop = false
      client = s.client
      begin_.call
      _, h = s.on(client)
      from = F::Source.new(F::FILE, 1 << 20)
      refused(code) { h.put(client.binary.stream(from), nil, { "signal" => -> { stop } }) }
      assert from.ended?, "#{code}: the stream is held"
    end
  end

  add("write", "a far end that does not answer, and an answer that is lost, have no status") do |dir, s|
    client = s.client({ "connect" => 200, "idle" => 200 })
    F.sources(client, dir).each do |what, (make, _, _)|
      [->(_, got) { got.read && got.gone? }, ->(_, got) { got.read }].each do |holds|
        _, h = s.on(client)
        s.clear
        s.holds = holds
        assert_equal(-1, H.refused { h.put(make.call) }.status, what)
        assert_equal 1, s.took.length, what
      end
    end
  end

  add("write", "a call that is told not to throw answers its entity, and explains what ended it") do |_, s|
    s.holds = ->(_, got) { got.read && got.say(500) }
    ent, h = s.on(s.client)
    explain = {}
    assert_same ent, h.put(F::FILE, nil, { "throw" => false, "explain" => explain })
    assert_nil h.info
    assert_equal true, explain.key?("err")
    refute_includes JSON.generate(explain), H.signature(1)
  end

  add("write", "a supplied fetch is given up on where nothing of its file moves, and only there", "stream") do |_, s|
    takes = nil
    fetch = lambda do |url, fetchdef|
      next ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef) unless url.start_with?(s.far)
      takes.call(fetchdef["body"])
      [{ "status" => 200, "headers" => {}, "body" => "" }, nil]
    end
    client = s.client({ "connect" => 400, "idle" => 400 }, {}, { "system" => { "fetch" => fetch } })
    put = lambda do |how|
      takes = how
      s.on(client)[1].put(client.binary.stream(F::Source.new(F::FILE), { "size" => F::SIZE }))
    end
    put.call(->(body) { sleep 0.1 while body.read(10000) })
    kinds = [->(_) { sleep 20 }, ->(body) { body.read(9) && sleep(20) }].map do |how|
      soon { refused("timeout") { put.call(how) }.timeout["kind"] }
    end
    assert_equal %w[connect idle], kinds
    client = s.client({ "connect" => 0, "idle" => 400 }, {}, { "system" => { "fetch" => fetch } })
    put.call(->(body) { sleep 0.6; nil while body.read(70000) })
  end

  add("write", "a file that the far end has took is there, whatever follows in its answer") do |_, s|
    _, h = s.on(s.client({ "idle" => 20_000 }))
    [->(got) { got.write("x") || got.gone? }, ->(got) { got.write("x") }].each do |follows|
      s.holds = lambda do |_, got|
        got.read
        got.head(200, { "content-length" => 9, "etag" => F::ETAG })
        follows.call(got) || true
      end
      soon { h.put(F::FILE) }
      assert_equal F::ETAG, h.info["etag"]
    end
  end

  add("write", "a file's request is tried again only where that stores it once", :retry) do |dir, s|
    s.holds = ->(n, got) { n == 1 && got.read && got.say(503) }
    client = s.client({}, { "retry" => { "active" => true, "delay" => { "min" => 1, "max" => 2 } } })
    %w[PUT POST PATCH].each do |method|
      s.states = ->(_) { { "method" => method } }
      F.sources(client, dir).each do |what, (make, again, _)|
        _, h = s.on(client)
        s.clear
        put = -> { h.put(make.call) }
        twice = again && method == "PUT"
        twice ? put.call : H.refused(&put)
        assert_equal twice ? 2 : 1, s.took.length, "#{method} of #{what}"
        assert F::FILE == s.took.last.body, "#{method} of #{what}"
      end
    end
  end

  add("own", "a file's request is tried again only where that stores it once", :retry) do |_, s, url|
    client = s.client({}, { "retry" => { "active" => true, "delay" => { "min" => 1, "max" => 2 } } })
    { "PUT" => 2, "POST" => 1, "PATCH" => 1 }.each do |method, times|
      s.clear
      s.holds = ->(n, got) { n == 1 && got.read && got.say(503) }
      put = -> { client.binary.link(url, { "method" => method }).put(F::FILE) }
      times == 2 ? put.call : H.refused(&put)
      assert_equal times, s.took.length, method
    end
  end

  add("write", "a stream that cannot go again is told of with what its request failed of", :retry, "stream") do |_, s|
    client = s.client({}, { "retry" => { "active" => true, "delay" => { "min" => 1, "max" => 2 } } })
    s.states = ->(_) { { "method" => "PUT" } }
    { "failed (status 503)" => "503", "failed (EOFError: end of file" => "end of file" }.each do |why, of|
      s.holds = lambda do |_, got|
        got.read
        got.lose(:answer) unless why.include?("status")
        got.say(503)
      end
      _, h = s.on(client)
      cause = refused("binary_source_spent", why) { h.put(client.binary.stream([F::FILE].each)) }.cause
      assert_includes cause.is_a?(Hash) ? cause["status"].to_s : cause.to_s, of
    end
  end

  add("write", "a redirect is followed with the file at the link's own origin, and no other way") do |_, s|
    client = s.client
    [[307, "/files/next", "PUT", true], [308, "/files/next", "POST", true], [302, "/files/next", "POST", false],
     [301, "/files/next", "POST", false], [307, "#{s.api}/files/back", "PUT", false]].each do |status, to, method, followed|
      s.clear
      s.states = ->(_) { { "method" => method } }
      s.holds = ->(n, got) { n == 1 && got.read && got.say(status, { "location" => to }) }
      _, h = s.on(client)
      if followed
        h.put(F::FILE)
        assert_equal [method, true], [s.took[1].method, F::FILE == s.took[1].body]
        bare(s.took[1], *SENT)
      else
        refused("binary_redirect_refused") { h.put(F::FILE) }
      end
      assert_equal followed ? 2 : 1, s.took.length, "#{status} to #{to}"
    end
  end

  add("write", "a link that states form fields takes the file after them, in a form", :form) do |dir, s|
    s.states = ->(_) { { "fields" => { "key" => "take/1", "policy" => "cG9saWN5", "size" => 7 } } }
    client = s.client
    F.sources(client, dir).each do |what, (make, _, length)|
      _, h = s.on(client)
      seen = []
      h.put(make.call, nil, { "progress" => ->(p) { seen << p } })
      got = s.took.last
      bare(got, *SENT)
      assert_equal ["POST", length.nil? ? nil : got.body.bytesize], [got.method, got.length], what
      parts = got.body.split("--#{got.headers["content-type"][/boundary="?([^"]+)/, 1]}".b)[1..-2].map do |part|
        head, body = part.split("\r\n\r\n".b, 2)
        body = body.delete_suffix("\r\n".b)
        "#{head[/name="([^"]*)"/, 1]}=#{F::FILE == body ? "the file" : body}"
      end
      assert_equal ["key=take/1", "policy=cG9saWN5", "size=7", "file=the file"], parts, what
      assert_equal [F::SIZE, F::SIZE], [seen.last["count"], h.info["size"]], what
    end
  end

  add("write", "a call given up on ends at once, as its file goes and as its source stalls") do |_, s|
    gone = Queue.new
    stop = false
    client = s.client
    signal = { "signal" => -> { stop } }
    _, h = s.on(client)
    s.holds = ->(_, got) { got.read && (stop = true) && gone << got.gone? }
    soon { refused("request_aborted") { h.put(F::FILE, nil, signal) } }
    assert gone.pop, "its connection is held"
    # The far end takes no more than what a socket holds.
    s.holds = ->(_, got) { got.head(100) && (stop = true) && sleep(1) }
    stop = false
    soon { refused("request_aborted") { h.put(F::FILE * 200, nil, signal) } }
    next unless H.has?("stream")
    s.holds = nil
    stop = false
    from = F::Source.new(F::FILE, F::HUGE)
    from.define_singleton_method(:read) do |*args|
      stop = true
      super(*args)
    end
    _, h = s.on(client)
    soon { refused("request_aborted") { h.put(client.binary.stream(from), nil, signal) } }
    assert from.ended?, "the source is held"
  end

  add("write", "the operation that ends a write is a call of its own, once the file is there", :end) do |_, s|
    steps = []
    client = F.hooked(s.client) { |stage, _| steps << "#{stage}:#{s.took.length}" if %w[PrePoint PreDone].include?(stage) }
    ent, h = s.on(client)
    steps.clear
    assert_same ent, h.put(F::FILE, nil, { "headers" => { "x-call" => "c1" } })
    assert_equal %w[PrePoint:0 PreDone:1 PrePoint:1 PreDone:1], steps
    assert_equal "c1", s.asked.last.headers["x-call"]
    # Given up on as it is asked for, the file is there and the call is not done.
    _, h = s.on(client)
    s.clear
    stop = false
    s.hands = ->(n, got) { n > s.asks && got.read && (stop = true) && got.say }
    soon { refused("request_aborted") { h.put(F::FILE, nil, { "signal" => -> { stop } }) } }
    assert_equal 1, s.took.length
  end

  add("write", "in test mode what is put at a link is kept, and is none to read by") do |_, s|
    client = s.offline
    _, h = s.on(client)
    h.put(H.has?("stream") ? StringIO.new("another take") : "another take")
    assert_equal 12, s.stored(client)["size"]
    by = client.binary.link(h.link("write")["url"])
    assert_same by, by.put("one more")
    assert_equal 8, s.stored(client)["size"]
    refused("binary_link_expired") { by.bytes }
  end

  add("write", "in test mode a file in a form is kept without the form", :form) do |_, s|
    client = s.offline
    _, h = s.on(client)
    link = h.link("write")
    assert_equal ["POST", true], [link["method"], link["fields"].key?("key")]
    h.put(client.binary.bytes("another take", { "type" => "audio/x-take" }))
    assert_equal [12, "audio/x-take"], s.stored(client).values_at("size", "type")
    by = client.binary.link(link["url"], { "method" => "POST",
      "headers" => { "content-type" => "multipart/form-data; boundary=x" } })
    assert_equal 400, H.refused { by.put("--x--") }.status
  end

  { "read" => ["read with GET", "PUT"], "write" => ["written with PUT or POST or PATCH", "GET"] }.each do |way, (moves, method)|
    add(way, "a link for another method, and a call without one, are told of in words") do |_, s|
      move = -> { s.on(s.client)[1].public_send(*(way == "read" ? [:bytes] : [:put, F::FILE])) }
      s.states = ->(_) { { "method" => method } }
      refused("binary_link_refused", "it is for a #{method}, and a file is #{moves}.", &move)
      s.states = ->(_) { { "url" => nil } }
      from = s.asks.zero? ? "the record that the entity has from" : "the answer to"
      action = s.ref.action.nil? ? "" : " (#{s.ref.action})"
      refused("binary_link_missing", "#{moves.split(" ")[0]} by a link, and #{from} #{s.ref.op}#{action} holds none at " \
        "link.href.", &move)
    end
  end

  # Every slot goes by the links that the model itself states.
  MODEL = lambda do |_, s|
    fact = s.facts[0]
    _, h = s.on(s.client)
    if s.ref.way == "read"
      assert F::FILE == h.bytes
    else
      h.put(F::FILE)
      assert_includes s.took[0].body, F::FILE
    end
    ends = s.ref.way == "write" && !s.ref.complete.nil? ? 1 : 0
    assert_equal [s.asks + ends, 1], s.counts
    stated = [fact["headers"], (fact["send"] || {})["headers"]].grep(Hash).flat_map(&:keys)
    bare(s.took[0], *SENT, *stated.map(&:downcase))
  end

  # A file without a type has the one that the slot's own operation declares, by the link too.
  TYPED = lambda do |_, s|
    way = H.direct_ways(s.ref.entity, s.ref.slot, "write")[0]
    link = { "write" => { "op" => s.ref.op, "action" => s.ref.action || "" } }
    _, h = s.on(s.client, { "action" => s.ref.slot, "link" => link, "write" => way["op"], "max" => 1 })
    h.put(F::FILE)
    want = way["media"].to_s.empty? || way["media"].include?("*") ? "audio/other" : way["media"]
    assert_equal want, s.took[0].headers["content-type"]
  end

  add("own", "each way of reading gives the file, and a printed link shows nothing") do |dir, s, url|
    by = s.client.binary.link(url, { "headers" => { "X-Ref" => "r1" } })
    assert_equal [nil, nil], [by.info, by.token]
    ways = readings(by, dir)
    [by.to_s, by.inspect, JSON.generate(by), JSON.generate([by])].each do |shown|
      refute_match(/localhost|#{H.signature("")}/, shown)
    end
    assert_equal [F::SIZE, "take.bin"], by.info.values_at("size", "name")
    assert_equal [0, ways], s.counts
    s.took.each { |got| bare(got, "accept-encoding", "x-ref") }
  end

  add("own", "each thing that holds a file is sent as the link says, and it answers the link") do |dir, s, url|
    client = s.client
    F.sources(client, dir).each do |what, (make, _, length)|
      by = client.binary.link(url, { "method" => "post", "type" => "audio/wav" })
      assert_same by, by.put(make.call), what
      got = s.took.last
      type = what == "typed bytes" ? "audio/x-take" : "audio/wav"
      assert_equal ["POST", type, length], [got.method, got.headers["content-type"], got.length], what
      assert F::FILE == got.body, "#{what}: another file came"
      bare(got, *SENT)
      assert_equal [F::SIZE, F::ETAG], by.info.values_at("size", "etag"), what
    end
  end

  add("own", "a type, a method or an end that is empty is none") do |_, s, url|
    by = s.client.binary.link(url, { "type" => "", "method" => "", "expires" => "" })
    assert F::FILE == by.bytes
    by.put(F::FILE)
    assert_equal [["GET", nil], ["PUT", "application/octet-stream"]],
      s.took.map { |got| [got.method, got.headers["content-type"]] }
  end

  add("own", "what is no URL of a file, or is over, is refused before a request there") do |_, s, url|
    client = s.client
    { "http://localhost:70000/files/take" => "not a URL", "file:///files/take" => "http",
      "http://localhost:#{"9" * 5000}/files/take" => "not a URL",
      url.sub("//", "//:pw@") => "a user name or a password", url.sub("//", "//me@") => "a user name" }.each do |bad, why|
      refused("binary_link_refused", why) { client.binary.link(bad).bytes }
    end
    ["2020-01-01", "2020-01-01T10:30"].each do |over|
      refused("binary_link_expired") { client.binary.link(url, { "expires" => over }).bytes }
    end
    assert_equal [0, 0], s.counts
  end

  add("own", "an end is read in each form that a far end writes a time in") do
    { "2026-08-31T10:00:00Z" => "2026-08-31T10:00:00.000Z",
      "2026-08-31T10:00:00.25-05:30" => "2026-08-31T15:30:00.250Z",
      "2026-12-31T23:59:59+02:00" => "2026-12-31T21:59:59.000Z", "2000-02-29" => "2000-02-29T00:00:00.000Z",
      "2100-03-01T00:00" => "2100-03-01T00:00:00.000Z", "2026-08-31T24:00:00Z" => "2026-09-01T00:00:00.000Z",
      "Mon, 31 Aug 2026 10:00:00 GMT" => "2026-08-31T10:00:00.000Z",
      "Mon Aug 31 10:00:00 2026" => "2026-08-31T10:00:00.000Z", "2026-13-01" => nil, "2026-00-10" => nil,
      "2026-08-00" => nil, "2026-08-31T25:00:00Z" => nil, "2026-08-31T10:60:00Z" => nil,
      "2026-08-31T10:00:61Z" => nil, "2026-08-31T24:00:01Z" => nil, "Mon, 31 Foo 2026 10:00:00 GMT" => nil,
      "soon" => nil }.each do |text, want|
      ends = ProjectNameBinaryLinkRequest.end_of(text)
      got = ends && ProjectNameBinaryLinkRequest.iso_time(ends["at"])
      want.nil? ? assert_nil(got, text) : assert_equal(want, got, text)
    end
  end

  add("own", "a link leads to plain http only where that is this machine, from it, or is named") do |_, s, _|
    refusal = lambda do |from, to, opts = {}|
      ctx = s.client({ "hosts" => [] }.merge(opts)).get_root_ctx
      ProjectNameUtilities.link_refusal(ctx, from && URI.parse(from), URI.parse(to))
    end
    api = "http://api.example.com/v1"
    over = "another origin is reached only over https"
    here = "http://localhost:1/v1"
    [[over, api, here], [over, here, api], [nil, here, "http://127.0.0.1:2/f"], [nil, api, "http://api.example.com/f"]]
      .each { |why, from, to| why.nil? ? assert_nil(refusal.call(from, to)) : assert_equal(why, refusal.call(from, to)) }
    named = { "hosts" => ["files.example.com"] }
    %w[http://files.example.com/f http://api.example.com/f].each { |to| assert_nil refusal.call(api, to, named) }
    assert_includes refusal.call(api, "https://other.example.com/f", named), "hosts option"
    assert_equal "it leaves https for http", refusal.call("https://api.example.com/v1", "http://files.example.com/f", named)
  end

  add("own", "an end is a time, in seconds, milliseconds or words, or a number of seconds from now") do |_, _, _|
    of = ->(stated) { ProjectNameBinaryLinkRequest.end_of(stated) }
    at = 1767263400000
    [at, at.to_s, at / 1000, "1767263400", "2026-01-01T10:30", "2026-01-01 10:30:00.000Z", "2026-01-01T12:30:00+02:00",
     "2026-01-01T12:30+0200", "Thu, 01 Jan 2026 10:30:00 GMT"].each do |stated|
      assert_equal({ "at" => at, "lasting" => false }, of.call(stated), stated.to_s)
    end
    assert_equal 1767225600000, of.call("2026-01-01")["at"]
    [60, "60", "0.5"].each do |lasts|
      got = of.call(lasts)
      assert_equal true, got["lasting"]
      assert_in_delta 1000 * lasts.to_f, got["at"] - ProjectNameBinaryLinkRequest.now_ms, 500
    end
    [nil, "", "soon", "10:30", "2026-13-01", "2026-W01", "9000000000000001", "9" * 5000, 10**5000].each do |none|
      assert_nil of.call(none), none.inspect
    end
  end

  add("own", "what a supplied fetch gives that is no answer ends the call, and its refusal is told of in text alone") do |_, s, url|
    said = nil
    by = s.client({}, {}, { "system" => { "fetch" => ->(_, _) { said } } }).binary.link(url)
    said = [nil, nil]
    refused("request_no_response") { by.bytes }
    said = ["no answer", nil]
    refused("request_invalid_response") { by.bytes }
    said = [nil, RuntimeError.new("the cable is out")]
    assert_includes H.refused { by.bytes }.message, "the cable is out"
    { "image/png" => false, "text/plain" => true }.each do |type, quoted|
      from = StringIO.new("what it says")
      said = [{ "status" => 500, "headers" => { "content-type" => type }, "stream" => from }, nil]
      told = refused("binary_link_failed") { by.bytes }.message.include?("what it says")
      assert_equal [quoted, true], [told, from.closed?], type
    end
  end

  add("own", "its URL is the one that a browser reads in the same text") do |_, s, _|
    of = s.offline.binary.method(:link)
    of.call("HTTPS://Files.example.test:443/a b/\u00e9\\take?sig='\"\u00e9").put("a take")
    assert_equal "a take", of.call("https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9").bytes
    of.call("https://files.example.test?sig=1").put("one")
    assert_equal "one", of.call("https://files.example.test/?sig=1").bytes
    assert_equal 404, H.refused { of.call("https://files.example.test:80/?sig=1").bytes }.status
  end

  add("own", "what the client allows holds it as it holds direct()") do |_, s, url|
    [{ "op" => ["load"] }, { "method" => ["PUT"] }].each do |allow|
      client = s.client({}, {}, { "allow" => allow })
      raw = client.direct({ "path" => "/thing" })["err"]
      err = H.refused { client.binary.link(url).bytes }
      assert_equal raw.code, err.code
      assert err.message.end_with?(raw.message), err.message
    end
    assert_equal [0, 0], s.counts
  end

  add("own", "at the API it carries what direct() sends, the credential of a provider too", :secrets) do |_, s, _|
    schemes = H::CONFIG["schemes"] || []
    next if schemes.empty?
    found = Object.new
    found.define_singleton_method(:lookup) { |_name| H::SECRETS[0] }
    found.define_singleton_method(:describe) { "the case" }
    client = s.client({}, { "secrets" => { "active" => true, "providers" => [found] } },
      { "auth" => { "active" => true } })
    client.direct({ "path" => "/files/take" })
    assert F::FILE == client.binary.link("#{s.api}/files/take").bytes
    # A signature is of its one request, and the two accept each its own answer.
    signer = schemes[0].dig("hmac", "header").to_s.downcase
    raw, own = s.took.map do |got|
      [got.path, got.headers.key?(signer), got.headers.except(signer, "accept", "accept-encoding")]
    end
    assert_equal raw, own
  end

  add("own", "one that is about to end is used to its end", *RESUMES) do |dir, s, url|
    path = File.join(dir, "own.bin")
    s.holds = ->(n, got) { n == 1 && F.broken(got) }
    s.client.binary.link(url, { "expires" => 1 }).save(path)
    assert_equal [true, "1,1"], [F::FILE == File.binread(path), s.sigs]
  end

  add("own", "its first refusal is final, and its error shows none of it") do |_, s, url|
    s.holds = ->(_, got) { got.say(403, { "content-type" => "text/plain" }, "gone: #{got.path}") }
    err = refused("binary_link_expired", "gone: ") { s.client.binary.link(url).bytes }
    assert_equal 1, s.took.length
    refute_includes H.quoted(err), H.signature(1)
  end

  add("own", "in test mode what is put at a URL is read there, and is in no slot") do
    client = ProjectNameSDK.test({}, H::Runner.at_path({ "feature" => { "binary" => { "active" => true } } }))
    by = -> { client.binary.link("https://files.example.test/take?sig=#{H.signature(1)}") }
    assert_equal 404, H.refused { by.call.bytes }.status
    by.call.put(F::FILE.byteslice(0, 1000))
    assert_equal F::FILE.byteslice(0, 1000), by.call.bytes
    assert_equal({}, client.features.find { |one| one.get_name == "test" }.slots)
  end

  add("own", "a kept part's token names the link, and goes on by one signed anew", *RESUMES) do |dir, s, url|
    path = File.join(dir, "own.bin")
    s.holds = ->(_, got) { F.broken(got) }
    client = s.client({ "attempts" => 1 })
    by = client.binary.link(url)
    err = refused("binary_truncated") { by.save(path, { "keepPartial" => true }) }
    token = JSON.parse(JSON.generate(by.token))
    assert_equal url, token["url"]
    refute_includes H.quoted(err), H.signature(1)
    # A token is kept for later, so its URL is a secret from then on.
    refute_includes client.get_utility.clean.call(client.get_root_ctx, url), H.signature(1)
    s.holds = nil
    s.clear
    refused("binary_resume_invalid") { s.client.binary.link(url.sub("take", "other")).save(path, { "resume" => token }) }
    s.client.binary.link(url.sub(H.signature(1), H.signature(2))).save(path, { "resume" => token })
    assert F::FILE == File.binread(path)
    assert_equal ["bytes=1000-69999"], s.took.map { |got| got.headers["range"] }
  end

  add("own", "the token that an error carries shows no link, and goes on by the same one", *RESUMES) do |dir, s, url|
    path = File.join(dir, "own.bin")
    s.holds = ->(n, got) { n == 1 && F.broken(got) }
    by = s.client({ "attempts" => 1 }).binary.link(url)
    token = JSON.parse(JSON.generate(refused("binary_truncated") { by.save(path, { "keepPartial" => true }) }.resume))
    refute_includes JSON.generate(token), H.signature(1)
    s.client.binary.link(url).save(path, { "resume" => token })
    assert_equal [true, "1,1"], [F::FILE == File.binread(path), s.sigs]
  end

  # The cases that this SDK can run, each with a link of its slot as the case states it.
  def self.cases(way, ref)
    forms = (H::PROBE.get_utility.codec || {})["multipart"].respond_to?(:call)
    can = { form: forms, end: !ref.complete.nil?, again: ref.kind != "record" }
    FEATURES.each { |name| can[name] = H.featured?(name.to_s) }
    ALL[way].select { |_, needs, _| needs.all? { |one| one.is_a?(String) ? H.has?(one) : can.fetch(one) } }
      .map do |name, needs, run|
        more = { "fields" => needs.include?(:form) ? "link.fields" : nil, "complete" => needs.include?(:end) ? ref.complete : nil }
        [name, ref, more, run]
      end
  end

  SLOTS = H.link_slots

  # Every slot by what the model states, and the other cases on one slot of each kind.
  def self.slots
    ran = []
    SLOTS.flat_map do |ref|
      label = "#{ref.entity}.#{ref.op}:#{ref.slot} #{ref.way}"
      unless H.direct_ops(ref.entity, ref.slot, ref.way).empty?
        next ref.way == "read" ? [] : [["#{label}: a file without a type", ref, { "media" => "audio/other" }, TYPED]]
      end
      one = [["#{label}: its file goes by the link that the model states", ref, nil, MODEL]]
      next one if ran.include?([ref.way, ref.kind])
      ran << [ref.way, ref.kind]
      one + cases(ref.way, ref).map { |name, *rest| ["#{label}: #{name}", *rest] }
    end
  end

  OFF = H.has?("indirect") ? nil : "this SDK does not have the indirect plugin active"
end

class ProjectNameBinaryIndirectTest < Minitest::Test
  include ProjectNameBinaryFar::Asserts
  include ProjectNameBinaryLinkCases

  none = ProjectNameBinaryLinkCases::SLOTS.empty? ? "this SDK declares no slot that a link moves" : nil
  F.counted(self, "indirect", OFF || none, ProjectNameBinaryLinkCases.slots.map do |name, ref, more, run|
    [name, ->(dir) { F::World.on(ref, more) { |s| instance_exec(dir, s, &run) } }]
  end)
end

# A link of the caller's own: no operation is behind it.
class ProjectNameBinaryLinkTest < Minitest::Test
  include ProjectNameBinaryFar::Asserts
  include ProjectNameBinaryLinkCases

  ref = ProjectNameBinaryLinkCases::SLOTS[0] || F::World::NONE
  F.counted(self, "link", OFF, ProjectNameBinaryLinkCases.cases("own", ref).map do |name, _, _, run|
    [name, ->(dir) { F::World.on(ref, {}) { |s| instance_exec(dir, s, "#{s.far}/files/take?sig=#{H.signature(1)}", &run) } }]
  end)
end

# The methods of a slot that a link moves, where this SDK cannot use one.
class ProjectNameBinaryIndirectOffTest < Minitest::Test
  include ProjectNameBinaryFar::Asserts

  def test_indirect_off_names_the_plugin
    ProjectNameBinaryLinkCases::SLOTS.each do |ref|
      F::World.on(ref) do |s|
        [{ "active" => false }, *(ProjectNameBinaryLinkCases::OFF.nil? ? [] : [{}])].each do |state|
          s.clear
          client = s.client(state)
          ent = client.public_send(ref.accessor)
          ent.data_set(H.held(ref))
          ent.match_set(H.held(ref))
          h = H.bound(ent, ref)
          moves = { "link" => [ref.way] }
          if H.direct_ops(ref.entity, ref.slot, ref.way).empty?
            moves.merge!(ref.way == "write" ? { "put" => [F::FILE] } :
              { "bytes" => [], "stream" => [], "open" => [], "pipe" => [StringIO.new], "save" => ["x"], "save_into" => ["x"] })
          end
          told = "is #{ref.way == "read" ? "read" : "written"} by a link: that needs the binary feature's indirect plugin"
          moves.each do |name, args|
            refused("binary_feature_inactive", name == "link" ? "indirect plugin" : told) { h.public_send(name, *args) }
          end
          refused("binary_feature_inactive", "indirect plugin") { client.binary.link("http://localhost:1/x") }
          assert_equal [0, 0], s.counts
          got = client.public_send(ref.accessor).public_send(ref.op, H.needs(ref.point)[1])
          refute_nil got.is_a?(Array) ? got[0] : got
        end
      end
    end
  end
end
