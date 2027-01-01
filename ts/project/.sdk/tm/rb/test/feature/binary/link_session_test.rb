# ProjectName SDK binary feature: upload sessions that a link opens
#
# What the shared cases cannot say: streams and files on a disk, sockets that are cut or
# stall, what Net::HTTP adds, a call given up on, threads, several endpoints, and what a
# client or the mock holds of an upload.
require_relative "link_support"

module ProjectNameBinaryFarSession
  F = ProjectNameBinaryFar
  H = ProjectNameBinarySupport

  SIZE = 700000
  STEP = 327680
  FILE = (F::C::BLOCK * 11).byteslice(0, SIZE)
  STEPS = { "session" => { "chunk" => STEP } }.freeze

  PLUGIN = {
    "google" => "session-google", "graph" => "session-graph", "ietf" => "session-rufh", "tus" => "session-tus",
  }.freeze
  GRAIN = { "google" => 262144, "graph" => 327680, "ietf" => 1, "tus" => 1 }.freeze
  SENT = %w[accept-encoding content-length content-type content-range tus-resumable upload-complete
            upload-draft-interop-version upload-offset].freeze

  # A session: of its file it has the digest, and how much each append brought.
  Held = Struct.new(:sum, :at, :took, :gone)

  # A storage that speaks as the vendor of a dialect does, to the links of a world.
  class Far
    attr_reader :s, :dialect
    # The size that a session states, how much of the nth append is kept, and what
    # answers it in the session's place.
    attr_accessor :size, :keeps, :breaks

    def initialize(world, dialect)
      @s = world
      @dialect = dialect
      @lock = Mutex.new
      afresh
      world.holds = ->(_, got) { answer(got) }
    end

    # What the far end is to do from here on, with no session of before.
    def afresh(keeps = nil, breaks = nil)
      @s.clear
      @held = {}
      @keeps = keeps
      @breaks = breaks
    end

    def mend
      @keeps = @breaks = nil
    end

    # The session of the nth link.
    def nth(number)
      of("/files/take?sig=#{H.signature(number)}")
    end

    def of(url)
      @lock.synchronize { @held[url] ||= Held.new(Digest::SHA256.new, 0, [], false) }
    end

    # The slot's handle, whose writes go by the link alone.
    def opened(client)
      @s.on(client, slot)
    end

    # The slot in a client, of the record that a token names.
    def again(client, token)
      ent = client.public_send(@s.ref.accessor)
      ent.match_set(token["match"])
      H.bound(ent, @s.ref).class.new(ent, { @s.ref.slot => slot }, @s.ref.slot)
    end

    private

    def slot
      ref = @s.ref
      link = { "op" => ref.op, "action" => ref.action || "", "session" => [@dialect] }
      direct = H.direct_ops(ref.entity, ref.slot, ref.way)[0]
      { "action" => ref.slot, "link" => { ref.way => link } }.merge(direct.nil? ? {} : { ref.way => direct, "max" => 1 })
    end

    def answer(got)
      held = of(got.path)
      if got.method == "DELETE" || held.gone
        status = held.gone ? 404 : 204
        held.gone = true
        return got.say(status)
      end
      start, _, whole = got.headers["content-range"].to_s.scan(/\d+/).map(&:to_i)
      whole = nil if start.nil? || got.headers["content-range"].start_with?("bytes */")
      start = got.method == "PATCH" ? got.headers["upload-offset"].to_i : whole && start
      number = held.took.length + 1
      if start.nil? || start != held.at
        got.read
        return start.nil? ? tell(got, held, false, 200) : got.say(409)
      end
      ends = take(got, held, @keeps&.call(number)) && got.headers["upload-complete"] == "?1"
      return true if @breaks&.call(number, got)
      tell(got, held, ends || held.at == whole, 202)
    end

    # Adds as much of an append as is kept, and says whether that is all of it.
    def take(got, held, most)
      count = 0
      # An append that is cut off leaves nothing.
      sum = held.sum.dup
      got.each_piece do |piece|
        piece = piece.byteslice(0, most - count) unless most.nil?
        count += piece.bytesize
        sum << piece
        break if count == most
      end
      held.sum = sum
      held.at += count
      held.took << count
      count == got.length
    end

    def tell(got, held, done, status)
      json = { "content-type" => "application/json" }
      vendor = %w[google graph].include?(@dialect)
      return got.say(201, json, '{"id":"far-1","name":"take.bin"}') if done && vendor
      return got.say(status, json, %({"nextExpectedRanges":["#{held.at}-"]})) if @dialect == "graph"
      return got.say(308, held.at.zero? ? {} : { "range" => "bytes=0-#{held.at - 1}" }) if vendor
      head = { "tus-resumable" => "1.0.0", "upload-offset" => held.at, "upload-length" => @size }
      head["upload-complete"] = done ? "?1" : "?0" if @dialect == "ietf"
      got.say(204, head.compact)
    end
  end

  # What the cases assert with, on sessions.
  module Asserts
    include F::Asserts

    # The session of the nth link holds the file whole, each byte of it once.
    def whole(far, number = 1)
      held = far.nth(number)
      assert_equal [SIZE, Digest::SHA256.hexdigest(FILE)], [held.at, held.sum.hexdigest], "session #{number}: #{held.took}"
      held.took
    end

    # An upload that is given up on as its session has taken an append, and its token.
    def halved(far, handle, opts = nil)
      stop = false
      far.breaks = lambda do |_, got|
        stop = true
        got.gone?
      end
      soon { refused("request_aborted") { handle.put(FILE, opts, { "signal" => -> { stop } }) } }
      far.mend
      JSON.parse(JSON.generate(handle.token))
    end
  end

  CASES = []

  # A case can need plugins, and be about some dialects alone.
  def self.add(name, *needs, of: PLUGIN.keys, &run)
    CASES << [name, needs, of, run]
  end

  add("each thing that holds a file goes in appends of a stated length, and nothing of the client's with it") do |dir, far|
    s = far.s
    client = s.client(STEPS)
    F.sources(client, dir, FILE).each do |what, (make, _, length)|
      far.afresh
      ent, h = far.opened(client)
      if length.nil?
        refused("binary_source_refused") { h.put(make.call) }
        # Only a dialect that can learn the size from the session asks for a link.
        assert_equal %w[google graph].include?(far.dialect) ? [0, 0] : [s.asks, 1], s.counts
        next
      end
      assert_same ent, h.put(make.call), what
      assert_equal 3, whole(far).length, what
      told = %w[google graph].include?(far.dialect) ? { "id" => "far-1", "name" => "take.bin" } : nil
      assert_equal [SIZE, told, nil], [h.info["size"], h.info["answer"], h.token], what
      s.took.each do |got|
        bare(got, *SENT)
        assert got.length || %w[GET HEAD].include?(got.method), "#{what}: a #{got.method} states no length"
      end
    end
  end

  add("a file of 64 MB goes in constant memory, and no more at once than its dialect takes") do |dir, far|
    client = far.s.client({ "session" => { "chunk" => 2 * F::HUGE } })
    F.huge_sources(client, dir).reject { |what, _| what == "a stream" }.each do |what, make|
      far.afresh
      _, h = far.opened(client)
      grew = F.grown { h.put(make.call) }
      held = far.nth(1)
      assert_equal far.dialect == "graph" ? [62586880, 4521984] : [F::HUGE], held.took, what
      assert_equal F.huge_sum, held.sum.hexdigest, what
      assert_operator grew, :<, F::MOST, what
    end
  end

  add("a stream of no size goes by the one that the option, its token or the session states", "stream") do |_, far|
    client = far.s.client(STEPS)
    stream = -> { client.binary.stream(F::Source.new(FILE)) }
    far.opened(client)[1].put(stream.call, { "size" => SIZE })
    whole(far)
    far.afresh
    token = halved(far, far.opened(client)[1])
    far.again(client, token).put(stream.call, { "resume" => token })
    whole(far)
    next if %w[google graph].include?(far.dialect)
    far.afresh
    far.size = SIZE
    far.opened(client)[1].put(stream.call)
    whole(far)
  end

  add("a stream whose size the option states goes by the link where its operation takes less", "stream") do |_, far|
    ref = far.s.ref
    link = { "op" => ref.op, "action" => ref.action || "", "session" => [far.dialect] }
    slot = { "action" => ref.slot, "write" => "update", "max" => SIZE - 1, "link" => { "write" => link } }
    client = far.s.client(STEPS)
    _, h = far.s.on(client, slot)
    h.put(client.binary.stream(F::Source.new(FILE)), { "size" => SIZE })
    whole(far)
  end

  add("a stream that declares no bytes goes as an empty file, and sends no append where it gives some",
      "stream") do |_, far|
    client = far.s.client(STEPS)
    from = F::Source.new(FILE, 9)
    refused("binary_source_refused") { far.opened(client)[1].put(client.binary.stream(from, { "size" => 0 })) }
    assert_equal [true, 0], [from.ended?, far.nth(1).at]
    assert_operator far.s.took.length, :<, 2
    next unless %w[ietf tus].include?(far.dialect)
    _, h = far.opened(client)
    h.put(client.binary.stream([].each, { "size" => 0 }))
    assert_nil h.token
  end

  add("no stage of an upload shows what the link of its session states for itself") do |_, far|
    s = far.s
    next if s.asks.zero?
    own = "own-5Vd8Yq2mHj"
    s.states = ->(_) { { "headers" => { "x-part" => own } } }
    client = s.client(STEPS)
    clean = client.get_utility.clean
    shown = []
    F.hooked(client) { |stage, ctx| shown << stage if JSON.generate(clean.call(ctx, ctx)).include?(own) }
    far.opened(client)[1].put(FILE)
    assert_equal [[], [own]], [shown, s.took.map { |got| got.headers["x-part"] }.uniq]
    whole(far)
  end

  add("a source that breaks ends the upload by its own error, and another goes on from there", "stream") do |_, far|
    client = far.s.client(STEPS)
    cut = Queue.new
    serve = far.s.holds
    far.s.holds = lambda do |number, got|
      serve.call(number, got)
    rescue StandardError
      cut << true
    end
    from = F::Source.new(FILE, SIZE)
    given = 0
    from.define_singleton_method(:read) do |length|
      raise IOError, "the disk is gone" if 400000 < given
      given += length
      super(length)
    end
    _, h = far.opened(client)
    refused("binary_source_refused") { h.put(client.binary.stream(from, { "size" => SIZE })) }
    assert from.ended?, "the stream is held"
    grain = GRAIN[far.dialect]
    token = h.token
    assert_equal STEP / grain * grain, token["offset"]
    # The append that it fails in comes cut, so the session has nothing of it.
    assert cut.pop
    assert_equal token["offset"], far.nth(1).at
    far.again(client, token).put(FILE, { "resume" => token })
    whole(far)
  end

  add("a source that breaks says why, whatever the transport says", "stream") do |_, far|
    fetch = lambda do |url, fetchdef|
      res, err = ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef)
      [res, err.nil? ? nil : RuntimeError.new("the pipe broke")]
    end
    client = far.s.client(STEPS, {}, { "system" => { "fetch" => fetch } })
    fails = F::Source.new(FILE)
    fails.define_singleton_method(:read) { |*args| @at > 100000 ? raise(IOError, "the disk is gone") : super(*args) }
    refused("binary_source_refused", "failed while it was sent") do
      far.opened(client)[1].put(client.binary.stream(fails, { "size" => SIZE }))
    end
  end

  add("a stream is read once, so what an append loses of it another file has to bring", "stream") do |_, far|
    client = far.s.client(STEPS)
    # Of the first append its answer is lost; of the second it says how much was taken.
    [[0, ->(_, _) { true }], [1000, nil]].each do |offset, breaks|
      far.afresh(->(_) { 1000 }, breaks)
      _, h = far.opened(client)
      refused("binary_source_spent") { h.put(client.binary.stream(F::Source.new(FILE), { "size" => SIZE })) }
      far.mend
      token = JSON.parse(JSON.generate(h.token))
      assert_equal offset, token["offset"]
      far.again(client, token).put(FILE, { "resume" => token })
      whole(far)
    end
  end

  add("an append whose answer is lost or late, or that is cut in two, goes on from what the session has") do |dir, far|
    client = far.s.client(STEPS.merge("connect" => 400, "idle" => 400))
    first = ->(run) { ->(number, got) { number == 1 && run.call(got) } }
    {
      "lost" => [nil, first.call(->(_) { true })],
      "late" => [nil, first.call(->(got) { got.gone? })],
      "cut" => [->(number) { number == 1 ? 100000 : nil }, first.call(->(_) { true })],
    }.each do |what, (keeps, breaks)|
      F.sources(client, dir, FILE).each do |source, (make, again, _)|
        next unless again
        far.afresh(keeps, breaks)
        far.opened(client)[1].put(make.call)
        assert_operator whole(far).length, :>=, 3, "#{what} of #{source}"
      end
    end
  end

  add("what an append is refused with is told of, in the far end's own words") do |_, far|
    says = ->(_, got) { got.say(400, { "content-type" => "application/json" }, '{"error":"no such take"}') }
    far.afresh(->(_) { 0 }, says)
    _, h = far.opened(far.s.client({ "session" => { "chunk" => STEP, "attempts" => 1 } }))
    assert_equal 400, refused("binary_link_failed", "no such take") { h.put(FILE) }.status
  end

  add("an offset of thousands of digits is none") do |_, far|
    many = "9" * 5000
    far.breaks = lambda do |number, got|
      next false unless number == 1
      got.say({ "google" => 308, "graph" => 202 }[far.dialect] || 204,
        { "upload-offset" => many, "range" => "bytes=0-#{many}", "tus-resumable" => "1.0.0", "upload-complete" => "?0",
          "content-type" => "application/json" }, far.dialect == "graph" ? %({"nextExpectedRanges":["#{many}-"]}) : "")
    end
    _, h = far.opened(far.s.client(STEPS))
    # The session is asked for what it holds, or the call is refused: never an error of Ruby's own.
    begin
      h.put(FILE)
      whole(far)
    rescue ProjectNameError => e
      assert_match(/\Abinary_/, e.code)
    end
  end

  add("an append that is refused until a date is made again then") do |_, far|
    far.breaks = ->(number, got) { number == 1 && got.say(503, { "retry-after" => (Time.now + 1).httpdate }) }
    _, h = far.opened(far.s.client(STEPS.merge("idle" => 5000)))
    soon(3) { h.put(FILE) }
    whole(far)
  end

  add("a session that says it is complete before a byte of the call's went is refused", of: ["ietf"]) do |_, far|
    far.s.holds = lambda do |_, got|
      got.say(204, { "upload-draft-interop-version" => "11", "upload-offset" => 5, "upload-complete" => "?1" })
    end
    _, h = far.opened(far.s.client(STEPS))
    refused("binary_session_conflict", "held a whole file") { h.put(FILE) }
    assert_nil h.token
  end

  add("a call given up on ends at once, and leaves what it has to another client") do |_, far|
    s = far.s
    ends = H.in_future(3600)
    s.states = ->(_) { { "expires" => ends } }
    token = halved(far, far.opened(s.client(STEPS))[1])
    assert_equal [SIZE, ends], token.values_at("size", "expires")
    assert_equal %w[binary$ dialect entity expires match offset sha256 size slot url], token.keys.sort
    assert_includes token["url"], H.signature(1)
    # Taken up again, it still ends when its link said.
    token = halved(far, far.again(s.client(STEPS), token), { "resume" => token })
    assert_equal ends, token["expires"]
    nxt = far.again(s.client(STEPS), token)
    nxt.put(FILE, { "resume" => token })
    whole(far)
    assert_nil nxt.token

    # As it waits for a refusal's time to pass, and before it begins.
    stop = false
    far.afresh(->(_) { 0 }, ->(_, got) { got.say(503, { "retry-after" => "30" }) && (stop = true) })
    _, h = far.opened(s.client(STEPS))
    soon { refused("request_aborted") { h.put(FILE, nil, { "signal" => -> { stop } }) } }
    refute_nil h.token
    far.afresh
    _, h = far.opened(s.client(STEPS))
    refused("request_aborted") { h.put(FILE, nil, { "signal" => -> { true } }) }
    assert_equal [0, 0], s.counts
  end

  add("the answers are let go, whatever a transport of the program's own leaves") do |_, far|
    client = far.s.client({ "session" => { "chunk" => STEP, "attempts" => 1 } })
    bodies = F.left(client, far.s.far)
    _, h = far.opened(client)
    token = nil
    h.put(FILE, nil, { "progress" => ->(_) { token ||= h.token } })
    client.binary.abort(token)
    assert_operator bodies.length, :>, 3
    bodies.each_with_index { |body, i| assert body.ended?, "the answer to request #{i + 1} of #{bodies.length} is held" }
  end

  add("an answer is read no further than it has to be, and one that breaks is none the less an answer") do |_, far|
    far.breaks = lambda do |number, got|
      next false unless number == 3
      got.head(far.dialect == "tus" ? 200 : 201, { "content-length" => 9, "upload-offset" => SIZE, "upload-complete" => "?1" })
      got.write("{}")
      got.gone?
    end
    _, h = far.opened(far.s.client(STEPS.merge("idle" => 300)))
    soon { h.put(FILE) }
    whole(far)
  end

  add("what an upload leaves on its call does not grow with its appends") do |_, far|
    names = %w[audit cache clienttrack cost debug idempotency metrics ratelimit retry telemetry timeout]
    on = names.select { |name| H.featured?(name) }.to_h { |name| [name, { "active" => true }] }
    few, many = [4 * STEP, STEP].map do |chunk|
      left = []
      client = F.hooked(far.s.client({ "session" => { "chunk" => chunk } }, on)) do |stage, ctx|
        left = F.sizes_of(ctx.out) if stage == "PreDone"
      end
      far.afresh
      far.opened(client)[1].put(F::C::BLOCK * 40)
      [far.nth(1).took.length, left]
    end
    assert_operator 2 * few[0], :<, many[0]
    assert_equal few[1], many[1]
  end

  add("abort() ends the session, and takes its token from every slot that holds it") do |_, far|
    client = far.s.client(STEPS)
    _, h = far.opened(client)
    token = halved(far, h)
    other = far.again(client, token)
    halved(far, other, { "resume" => token })
    client.binary.abort(token)
    assert_equal [true, nil, nil], [far.nth(1).gone, h.token, other.token]
    bare(far.s.took.last, *SENT)
    # One of no slot is ended as direct() asks, where the client allows that.
    client = far.s.client({}, {}, { "allow" => { "op" => ["load"] } })
    err = H.refused { client.binary.abort(token.merge("entity" => "link", "slot" => "")) }
    assert_equal client.direct({ "path" => "/thing" })["err"].message, err.message
  end

  add("a client holds nothing of an upload that is done, or whose entity is gone") do |_, far|
    client = far.s.client(STEPS)
    open = client._binary.instance_variable_get(:@open)
    held = Array.new(4) do |i|
      _, h = far.opened(client)
      i.even? ? halved(far, h) : h.put(FILE)
      h
    end
    assert_equal 2, open.length
    assert_equal 2, held.count(&:token)
    held = nil
    # What the stack still names is not collected, so another frame makes the last one.
    settle("it holds #{open.length} upload(s)") do
      GC.start
      far.again(client, { "match" => {} }).token
      open.values.count(&:weakref_alive?) < 2
    end
  end

  add("an upload that is over, or has failed, leaves neither its context nor its file") do |dir, far|
    F.sources(far.s.client, dir, FILE).to_a.product([false, true]).each do |(what, (make, again, _)), fails|
      far.afresh(nil, fails ? ->(_, got) { got.say(400) } : nil)
      client = far.s.client({ "session" => { "chunk" => STEP, "attempts" => 1 } })
      left = F.outliving?(client, make) do |file|
        _, h = far.opened(client)
        # A stream gives the bytes of an append once.
        code = again ? "binary_link_failed" : "binary_source_spent"
        put = -> { h.put(file, { "size" => SIZE }) }
        fails ? refused(code, &put) : put.call
      end
      refute left, "#{what}#{fails ? ' that fails' : ''}"
    end
  end

  add("uploads of one client at once go each by a session of its own, and their tokens can be read") do |_, far|
    client = far.s.client(STEPS)
    handles = Array.new(6) { far.opened(client)[1] }
    puts = handles.map { |h| Thread.new { h.put(FILE) } }
    while puts.any?(&:alive?)
      handles.each(&:token)
      sleep 0.001
    end
    puts.each(&:value)
    (1..6).each { |number| whole(far, number) }
  end

  add("an upload is one run of the pipeline, and its progress is the file's") do |_, far|
    stages = []
    counts = []
    _, h = far.opened(F.hooked(far.s.client(STEPS)) { |stage, _| stages << stage })
    stages.clear
    h.put(FILE, nil, { "progress" => ->(p) { counts << p["count"] } })
    assert_equal %w[PrePoint PreSpec PreRequest PreResponse PreResult PreDone], stages
    assert_equal [counts.sort, SIZE], [counts, counts.last]
  end

  add("an upload that goes on needs no route, and takes no other endpoint's session") do |_, far|
    s = far.s
    token = halved(far, far.opened(s.client(STEPS))[1])
    op = H::CONFIG.dig("entity", s.ref.entity, "op", s.ref.op)
    points = op["points"]
    asking = lambda do |name|
      select = s.ref.point["select"] || {}
      s.ref.point.merge("select" => select.merge("exist" => (select["exist"] || []) + [name]))
    end
    op["points"] = [asking.call("quality"), asking.call("bitrate")]
    s.clear
    refused("point_no_match") { far.again(s.client(STEPS), token).put(FILE) } unless s.ref.kind == "record"
    far.again(s.client(STEPS), token).put(FILE, { "resume" => token })
    assert_equal 0, s.counts[0]
    whole(far)
    other = (PLUGIN.keys - [far.dialect]).find { |one| H.has?(PLUGIN[one]) }
    next if s.ref.kind != "action" || other.nil?
    op["points"] = [s.ref.point, s.ref.point.merge("links" => [s.facts[0].merge("session" => other)],
      "select" => (s.ref.point["select"] || {}).merge("$action" => "other"))]
    s.clear
    refused("binary_resume_invalid") { far.again(s.client, token).put(FILE, { "resume" => token.merge("dialect" => other) }) }
    assert_equal [0, 0], s.counts
  ensure
    op["points"] = points
  end

  # A server here would join a length that comes twice, as its reader does.
  add("a request without a body states that length, once", of: ["google"]) do |_, far|
    far.breaks = ->(_, got) { got.say(500) }
    client = far.s.client({ "session" => { "chunk" => STEP, "attempts" => 1 } })
    _, h = far.opened(client)
    assert_equal 500, H.refused { h.put(FILE) }.status
    client.binary.abort(h.token)
    lengths = far.s.took.map { |got| [got.method, got.headers["content-length"], got.headers["transfer-encoding"]] }
    assert_equal [["PUT", "0", nil], ["PUT", "262144", nil], ["DELETE", "0", nil]], lengths
  end

  add("in test mode a file goes in a session of the mock's, and one that is ended is gone") do |_, far|
    client = far.s.offline
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    appends = 0
    utility.fetcher = lambda do |ctx, url, fetchdef|
      appends += 1 if (fetchdef["transfer"] || {})["append"]
      inner.call(ctx, url, fetchdef)
    end
    begun = lambda do
      _, h = far.opened(client)
      appends = 0
      refused("request_aborted") { h.put(FILE, { "chunk" => STEP }, { "signal" => -> { appends > 1 } }) }
      [h, JSON.parse(JSON.generate(h.token))]
    end
    h, token = begun.call
    h.put(FILE, { "resume" => token })
    assert_equal ["\"#{Digest::SHA256.hexdigest(FILE)[0, 32]}\"", 3], [far.s.stored(client)["etag"], appends]
    h, token = begun.call
    client.binary.abort(token)
    assert_equal 404, refused("binary_session_expired") { h.put(FILE, { "resume" => token }) }.status
  end

  add("in test mode a session's own answers are whole, whatever the network does to a file") do |_, far|
    client = far.s.offline({ "body" => { "corrupt" => { "at" => 1 } } })
    far.opened(client)[1].put(FILE, { "chunk" => STEP })
    assert_equal SIZE, far.s.stored(client)["size"]
  end

  # What a far end answers to a read of the offset, to an append, to the last one, to an
  # offset of no size, and to a request to end it.
  ANSWERS = {
    "tus" => [[200, { "upload-offset" => "0", "upload-length" => "10" }], [204, { "upload-offset" => "5" }],
              [204, { "upload-offset" => "10" }], [200, { "upload-offset" => "0" }], [204, {}]],
    "ietf" => [[204, { "upload-offset" => "0", "upload-complete" => "?0", "upload-length" => "10" }],
               [204, { "upload-offset" => "5", "upload-complete" => "?0" }],
               [200, { "upload-offset" => "10", "upload-complete" => "?1" }],
               [204, { "upload-offset" => "0", "upload-complete" => "?0" }], [204, {}]],
    "google" => [[308, {}], [308, { "range" => "bytes=0-4" }], [200, {}, { "id" => "r1" }], [308, {}], [499, {}]],
    "graph" => [[200, {}, { "expirationDateTime" => "then", "nextExpectedRanges" => ["0-"] }],
                [202, {}, { "expirationDateTime" => "then", "nextExpectedRanges" => ["5-"] }],
                [201, {}, { "id" => "r1" }],
                [200, {}, { "expirationDateTime" => "then", "nextExpectedRanges" => ["0-"] }], [204, {}]],
  }.freeze

  add("in test mode a session answers as its protocol has it") do |_, far|
    own = { "tus" => { "tus-resumable" => "1.0.0" }, "ietf" => { "upload-draft-interop-version" => "11" } }[far.dialect]
    plugin = far.s.client._binary.plugins[PLUGIN[far.dialect]]
    answer = plugin["link"]["far"]["answer"]
    made = [["offset", 0, 10], ["append", 5, 10], ["append", 10, 10], ["offset", 0, nil], ["abandon", nil, 10]]
    said = made.map do |phase, offset, size|
      got = answer.call({ "phase" => phase, "offset" => offset, "size" => size, "complete" => offset == 10,
        "record" => { "id" => "r1" }, "expires" => "then" }.compact)
      [got["status"], got["headers"] || {}, got["json"]].compact
    end
    assert_equal ANSWERS[far.dialect].map { |status, headers, *json| [status, (own || {}).merge(headers), *json] }, said
  end

  add("in test mode a session is one of the mock's own, and takes each byte once") do |_, far|
    client = far.s.offline
    _, h = far.opened(client)
    put = ->(url, dialect) { client.binary.link(url, { "session" => dialect }).put(FILE) }
    url = h.link("write")["url"]
    refute_equal url, h.link("write")["url"] unless far.s.ref.kind == "record"
    ["https://files.example.test/take", url.split("?")[0], url.sub("/p1/", "/p2/"), url.sub("expires=", "expires=9"),
     url.sub("upload=", "upload=9")].each do |other|
      assert_equal 404, refused("binary_session_expired") { put.call(other, far.dialect) }.status, other
    end
    (PLUGIN.keys - [far.dialect]).select { |one| H.has?(PLUGIN[one]) }.each do |other|
      refused("binary_session_expired") { put.call(url, other) }
    end
    begin
      clock = ProjectNameTestFeature.method(:now_ms)
      ProjectNameTestFeature.define_singleton_method(:now_ms) { clock.call + 86_400_000 }
      assert_equal 404, refused("binary_session_expired") { put.call(url, far.dialect) }.status
    ensure
      ProjectNameTestFeature.define_singleton_method(:now_ms, clock)
    end

    # Neither appends before each has read that the session holds nothing.
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    asked = Queue.new
    utility.fetcher = lambda do |ctx, to, fetchdef|
      appends = (fetchdef["transfer"] || {})["append"]
      sleep 0.01 while appends && asked.length < 2
      res = inner.call(ctx, to, fetchdef)
      asked << true unless appends
      res
    end
    ends = Array.new(2) do
      Thread.new do
        put.call(url, far.dialect)
        true
      rescue ProjectNameError
        false
      end
    end
    assert ends.map(&:value).any?, "neither goes"
    assert_equal SIZE, far.s.stored(client)["size"]
    utility.fetcher = inner
    refused(far.dialect == "graph" ? "binary_session_expired" : "binary_session_conflict") { put.call(url, far.dialect) }
  end

  add("a token that no upload wrote is refused before a request goes") do |_, far|
    client = far.s.client(STEPS)
    url = "#{far.s.far}/files/take?sig=#{H.signature(1)}"
    token = halved(far, far.opened(client)[1])
    far.s.clear
    user = "user name or a password"
    many = "9" * 5000
    [[user, { "url" => url.sub("//", "//:pw@") }], [user, { "url" => url.sub("//", "//me@") }],
     ["no SHA-256", { "sha256" => 7 }], *%w[offset size].product([many, many.to_i])
      .map { |name, value| ["", { name => value }] }].each do |says, bad|
      refused("binary_resume_invalid", says) { far.again(client, token).put(FILE, { "resume" => token.merge(bad) }) }
    end
    own = { "binary$" => "session", "entity" => "link", "slot" => "", "dialect" => far.dialect, "url" => url,
            "match" => {}, "size" => SIZE, "offset" => 0 }
    [{ "slot" => "take" }, { "dialect" => "zip" }, { "entity" => "no-such" }].each do |bad|
      refused("binary_resume_invalid", "no slot") { client.binary.abort(own.merge(bad)) }
    end
    assert_equal [0, 0], far.s.counts
    client.binary.abort(own)
    assert far.nth(1).gone
  end

  add("the JSON of an answer is read where a supplied fetch gives that alone", of: %w[google graph]) do |_, far|
    fetch = lambda do |url, fetchdef|
      res, err = ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef)
      next [res, err] if res.nil? || !url.start_with?(far.s.far)
      text = res["stream"].nil? ? res["body"].to_s : res["stream"].to_enum(:each).to_a.join
      [res.slice("status", "statusText", "headers").merge("json" => -> { text.empty? ? nil : JSON.parse(text) }), err]
    end
    _, h = far.opened(far.s.client(STEPS, {}, { "system" => { "fetch" => fetch } }))
    h.put(FILE)
    whole(far)
    assert_equal({ "id" => "far-1", "name" => "take.bin" }, h.info["answer"])
  end

  add("an answer that is no JSON tells of none", of: %w[google graph]) do |_, far|
    status = far.dialect == "graph" ? 200 : 201
    far.afresh(nil, ->(number, got) { number == 3 && got.say(status, {}, "it is there") })
    _, h = far.opened(far.s.client(STEPS))
    h.put(FILE)
    whole(far)
    assert_nil h.info["answer"]
  end

  add("a link of the caller's own opens a session, and its token names it") do |_, far|
    url = "#{far.s.far}/files/take?sig=#{H.signature(1)}"
    by = -> { far.s.client(STEPS).binary.link(url, { "session" => far.dialect }) }
    first = by.call
    token = halved(far, first)
    assert_equal url, token["url"]
    nxt = by.call
    assert_same nxt, nxt.put(FILE, { "resume" => token })
    whole(far)
    assert_equal [0, SIZE], [far.s.counts[0], nxt.info["size"]]
    refused("binary_link_refused") { nxt.bytes }
  end

  MODEL = lambda do |_, far|
    far.opened(far.s.client(STEPS))[1].put(FILE)
    whole(far)
  end

  REFUSED = lambda do |_, far|
    refused("binary_feature_inactive", PLUGIN[far.dialect]) { far.opened(far.s.client)[1].put(FILE) }
  end

  SLOTS = H.link_slots(PLUGIN.keys).select { |ref| ref.way == "write" }

  # Each session that the model states, and the cases in each dialect: all on the first slot,
  # of those that no operation writes itself before any other, and on another kind the first.
  def self.cases
    stated = SLOTS.flat_map do |ref|
      ref.point["links"].select { |fact| ref.slot == fact["slot"] && H.has?(PLUGIN[fact["session"]].to_s) }
        .map { |fact| [ref, fact["session"], "a file goes by the link that the model itself states", nil, MODEL] }
    end
    kinds = SLOTS.sort_by.with_index { |ref, i| [H.direct_ops(ref.entity, ref.slot, ref.way).length, i] }.uniq(&:kind)
    stated + kinds.each_with_index.flat_map do |ref, i|
      PLUGIN.flat_map do |dialect, plugin|
        more = { "session" => dialect }
        next [[ref, dialect, "without its plugin a session is refused by that name", more, REFUSED]] unless H.has?(plugin)
        (i.zero? ? CASES : CASES.take(1)).select { |_, needs, of, _| of.include?(dialect) && needs.all? { |one| H.has?(one) } }
          .map { |name, _, _, run| [ref, dialect, name, more, run] }
      end
    end
  end

  LACKS = if !H.has?("indirect")
            "this SDK does not have the indirect plugin active"
          elsif SLOTS.empty?
            "this SDK declares no slot that such a session writes"
          end
end

class ProjectNameBinaryLinkSessionTest < Minitest::Test
  include ProjectNameBinaryFarSession::Asserts
  include ProjectNameBinaryFarSession

  cases = (LACKS.nil? ? ProjectNameBinaryFarSession.cases : []).map do |ref, dialect, name, more, run|
    ["#{ref.entity}.#{ref.op}:#{ref.slot} #{dialect}: #{name}", lambda do |dir|
      F::World.on(ref, more) { |s| instance_exec(dir, ProjectNameBinaryFarSession::Far.new(s, dialect), &run) }
    end]
  end
  F.counted(self, "linked sessions", LACKS, cases)
end
