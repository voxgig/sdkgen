# ProjectName SDK binary feature: what the suites of its links and uploads share
#
# Servers on real sockets, and files to read and send, for what the shared cases
# cannot say: streams, disks, lost connections, signals, threads and hooks.
require "digest"
require "objspace"
require "socket"
require "stringio"
require "tmpdir"
require "weakref"
require "zlib"
require_relative "corpus_support"

module ProjectNameBinaryFar
  C = ProjectNameBinaryCorpus
  H = ProjectNameBinarySupport

  SIZE = 70000
  FILE = C::BLOCK.byteslice(0, 65536) + C::BLOCK.byteslice(0, SIZE - 65536)
  ETAG = '"v1"'
  HUGE = 64 << 20
  # How much of a file of 64 MB may be held at once.
  MOST = 4 << 20

  # A request at a server, and its answer.
  class Exchange
    attr_reader :method, :path, :headers, :length, :body

    def initialize(sock)
      @sock = sock
      @method, @path = sock.gets("\r\n").to_s.split(" ")
      @headers = {}
      while (line = sock.gets("\r\n")) && line != "\r\n"
        name, value = line.chomp.split(":", 2)
        @headers[name.downcase] = [@headers[name.downcase], value.strip].compact.join(", ")
      end
      # None where the body comes in chunks.
      @length = @headers["content-length"]&.to_i
      # Node's server and nginx refuse a request that states both.
      return unless @length && @headers.key?("transfer-encoding")
      say(400)
      @method = nil
    end

    # What the client sends, a piece at a time.
    def each_piece
      return yield(@body) unless @body.nil?
      if @headers["transfer-encoding"] == "chunked"
        while (size = @sock.gets("\r\n").to_i(16)).positive?
          yield @sock.read(size)
          @sock.read(2)
        end
        return @sock.gets("\r\n")
      end
      left = @length.to_i
      while left.positive?
        piece = @sock.readpartial([left, 65536].min)
        left -= piece.bytesize
        yield piece
      end
    end

    def read
      @body ||= to_enum(:each_piece).reduce("".b) { |all, piece| all << piece }
    end

    # Whether the client sends the whole of what it began.
    def whole?
      !read.nil?
    rescue StandardError
      false
    end

    def head(status, headers = {}, body = "")
      lines = { "connection" => "close" }.merge(headers).map { |name, value| "#{name}: #{value}\r\n" }
      @sock.write("HTTP/1.1 #{status} X\r\n#{lines.join}\r\n".b + kept(body)) unless @lost == :answer
    end

    # In one write, as a second can be lost where the connection closes on a body unread.
    def say(status = 200, headers = {}, body = "")
      head(status, { "content-length" => body.bytesize }.merge(headers), body)
      true
    end

    def write(bytes)
      @sock.write(kept(bytes)) unless @lost == :answer
    end

    def kept(bytes)
      @lost.nil? ? bytes.b : bytes.byteslice(0, 1).b
    end

    # Loses the `:answer` to this request, or the `:rest` of it after its body's first byte.
    def lose(what)
      @lost = what
    end

    # Waits for the client to close its connection, and says whether it did.
    def gone?
      !IO.select([@sock], nil, nil, 20).nil? && @sock.read_nonblock(1).nil?
    rescue EOFError, SystemCallError
      true
    end
  end

  # Answers each request on a connection of its own.
  class Server
    attr_reader :port

    def initialize(&answer)
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @accepting = Thread.new do
        loop { Thread.new(@server.accept) { |sock| serve(sock, answer) } }
      end
    end

    def serve(sock, answer)
      got = Exchange.new(sock)
      answer.call(got) unless got.method.nil?
    rescue StandardError
      nil
    ensure
      sock.close
    end

    def close
      @accepting.kill
      @server.close
    end
  end

  # A slot whose links one server, the API, hands out, and the storage that they lead to
  # on another host.
  class World
    # What stands for the slot of a link that no operation hands out.
    NONE = H::Slot.new(entity: "", slot: "", op: "", point: { "links" => [] }, way: "read", kind: "").freeze

    attr_reader :ref, :facts, :api, :far
    # What the nth link states beside its URL, and what answers a server's nth request in
    # place of its usual answer, where it does.
    attr_accessor :states, :hands, :holds

    # Runs with the slot's links stated as `more` says, or as the model does.
    def self.on(ref, more = nil)
      facts = more.nil? ? nil : [{
        "url" => "link.href", "expires" => "link.until", "method" => "link.method", "headers" => "link.headers",
        "slot" => ref.slot, "dir" => ref.way,
      }.merge(more).compact]
      facts ||= ref.point["links"].select { |fact| ref.slot == fact["slot"] && ref.way == fact["dir"] }
      world = new(ref, facts)
      ref.equal?(NONE) ? yield(world) : H.stating(ref, facts) { yield world }
    ensure
      world&.close
    end

    def initialize(ref, facts)
      @ref = ref
      @facts = facts
      @lock = Mutex.new
      @asked = []
      @took = []
      @links = 0
      @servers = [Server.new { |got| answer_api(got) }, Server.new { |got| answer_far(got) }]
      @api = "http://127.0.0.1:#{@servers[0].port}"
      @far = "http://localhost:#{@servers[1].port}"
    end

    def close
      @servers.each(&:close)
    end

    def asked
      @lock.synchronize { @asked.dup }
    end

    def took
      @lock.synchronize { @took.dup }
    end

    # Forgets what has come so far, and the links handed out.
    def clear
      @lock.synchronize do
        @asked.clear
        @took.clear
        @links = 0
      end
    end

    # How many requests the API had, and the storage.
    def counts
      [asked.length, took.length]
    end

    # The links that the storage was asked at, by their number.
    def sigs
      took.map { |got| got.path.split(H.signature(""))[1] }.join(",")
    end

    # How many requests to the API bring a link: none for a record that stated it.
    def asks
      @ref.kind == "record" ? 0 : 1
    end

    def client(binary = {}, features = {}, opts = {})
      ProjectNameBinaryFar.client(@api, binary, features, H.credentialed(opts))
    end

    # A client in test mode, whose slot holds the file.
    def offline(net = {})
      held = ->(value) { { @ref.entity => { "p1" => value } } }
      ProjectNameSDK.test({
        "net" => net, "entity" => held.call(H.needs(@ref.point)[0].merge("id" => "p1")),
        "binary" => held.call({ name => { "data" => FILE, "type" => media } }),
      }, Runner.at_path({ "feature" => { "binary" => { "active" => true } } }))
    end

    # What the slot holds in test mode.
    def stored(client)
      client.features.find { |feature| feature.get_name == "test" }.slots.dig(@ref.entity, "p1", name)
    end

    # An entity that has what the slot's link comes from, and the slot's handle. The call
    # that answers a record is no part of a case.
    def on(client, slot = nil)
      ent = client.public_send(@ref.accessor)
      if @ref.kind == "record"
        got = ent.public_send(@ref.op, H.needs(@ref.point)[1].merge("id" => "p1"))
        ent = got.is_a?(Array) ? got[0] : got
        @lock.synchronize { @asked.clear }
      else
        ent.data_set(H.held(@ref))
        ent.match_set(H.held(@ref))
      end
      handle = H.bound(ent, @ref)
      [ent, slot.nil? ? handle : handle.class.new(ent, { @ref.slot => slot }, @ref.slot)]
    end

    # Answers a request that a proxy was sent, as the host in its URL does.
    def pass(got)
      far = got.path.start_with?(@far)
      got.path.sub!(%r{\Ahttp://[^/]+}, "")
      far ? answer_far(got) : answer_api(got)
    end

    # The type that the model states for the file, a pattern filled in.
    def media
      stated = @facts[0]["media"]
      stated.is_a?(String) ? stated.sub("*/*", "application/octet-stream").sub("/*", "/x-take") : "application/octet-stream"
    end

    private

    Runner = ProjectNameTestRunner

    def name
      @ref.slot.empty? ? "$body" : @ref.slot
    end

    def came(list, got)
      @lock.synchronize { list << got }.length
    end

    def answer_api(got)
      return answer_far(got) if got.path.start_with?("/files/")
      n = came(@asked, got)
      return if @hands&.call(n, got)
      got.read
      ends = H.completing(@ref)
      point = !ends.nil? && at?(ends, got.path) ? ends : @ref.point
      record = H.needs(point)[0].merge("id" => "p1")
      headers = {}
      if point.equal?(@ref.point)
        link = @lock.synchronize { @links += 1 }
        parts = { "url" => "#{@far}/files/take?sig=#{H.signature(link)}", "part" => "part-#{link}" }
        headers = beside(record).merge(H.linked(record, @facts[0], parts.merge(@states&.call(link) || {})))
        record = [record] if @ref.op == "list"
      end
      said = C.recorded(point, record, headers)
      got.say(200, said["headers"], JSON.generate(said["body"]["json"]))
    end

    # The links to the files of other slots, which one record can hold as well. They lead
    # nowhere.
    def beside(record)
      others = @ref.point["links"].reject { |one| one["slot"] == @ref.slot }
      others.map { |one| H.linked(record, one, { "url" => "#{@far}/none" }) }.reduce({}, :merge)
    end

    def at?(point, path)
      sent = path.split("?")[0].split("/").drop(1)
      sent.length == point["parts"].length &&
        point["parts"].zip(sent).all? { |part, one| part.start_with?("{") || part == one }
    end

    def answer_far(got)
      n = came(@took, got)
      return got.say(404) if got.path == "/none"
      return if @holds&.call(n, got)
      got.read
      head = { "etag" => ETAG }
      return got.say(200, head) unless got.method == "GET"
      head.merge!("content-type" => media, "content-disposition" => 'attachment; filename="take.bin"')
      from = got.headers["range"].to_s[/\Abytes=(\d+)-/, 1]
      return got.say(200, head, FILE) if from.nil? || ETAG != (got.headers["if-range"] || ETAG)
      got.say(206, head.merge("content-range" => "bytes #{from}-#{SIZE - 1}/#{SIZE}"), FILE.byteslice(from.to_i..))
    end
  end

  # A client of a case's own. A project can start `retry`, so it is off where a case does
  # not ask for it.
  def self.client(base, binary = {}, features = {}, opts = {})
    calm = H.featured?("retry") ? { "retry" => { "active" => false } } : {}
    H.sdk({
      "base" => base, "path" => { "prefix" => "", "suffix" => "" },
      "feature" => calm.merge(features, { "binary" => { "active" => true }.merge(binary) }),
    }.merge(opts))
  end

  # How much each list and map holds that a value leads to, short of the client.
  def self.sizes_of(value, name = "out", seen = {}.compare_by_identity)
    return [] if seen.key?(value)
    seen[value] = true
    case value
    when Hash
      ["#{name} #{value.length}"] + value.flat_map { |key, held| sizes_of(held, "#{name}.#{key}", seen) }
    when Array
      ["#{name} #{value.length}"] + value.flat_map { |held| sizes_of(held, name, seen) }
    when Proc, Module, Thread, Mutex, ProjectNameSDK, ProjectNameContext
      []
    else
      value.instance_variables.flat_map { |part| sizes_of(value.instance_variable_get(part), name + part.to_s, seen) }
    end
  end

  # Starts the file, and breaks the connection off.
  def self.broken(got)
    got.read
    got.head(200, { "content-length" => SIZE, "etag" => ETAG })
    got.write(FILE.byteslice(0, 1000))
    true
  end

  # Starts the file, waits for the client to go, and says whether it did.
  def self.stalled(got)
    broken(got)
    got.gone?
  end

  # A stream of a program's own, which gives `bytes`, or as much of a file as is asked for,
  # the same each time.
  class Source
    def initialize(bytes, size = bytes.bytesize)
      @bytes = bytes
      @size = size
      @at = 0
      @closed = false
    end

    def read(length = nil)
      return length.nil? ? "".b : nil if @size <= @at
      at = @at % @bytes.bytesize
      piece = @bytes.byteslice(at, [length || @size, @size - @at].min)
      @at += piece.bytesize
      piece
    end

    def close
      @closed = true
    end

    # Whether it was let go: one that is read whole stays its owner's to close.
    def ended?
      @closed || @size <= @at
    end
  end

  # Gives each answer of a far end a body that the transport leaves open, as one of a
  # program's own can, and lists those bodies. `more` follows an answer's own text.
  def self.left(client, far, more = " " * 200000)
    utility = client.get_root_ctx.utility
    inner = utility.fetcher
    bodies = []
    utility.fetcher = lambda do |ctx, url, fetchdef|
      res, err = inner.call(ctx, url, fetchdef)
      next [res, err] if res.nil? || !url.start_with?(far)
      text = res["stream"].nil? ? res["body"].to_s : res["stream"].to_enum(:each).to_a.join
      bodies << Source.new(text.b + more)
      yield if block_given?
      [res.merge("stream" => bodies.last, "body" => nil), err]
    end
    bodies
  end

  def self.huge
    Source.new(C::BLOCK, HUGE)
  end

  def self.huge_sum
    @huge_sum ||= begin
      hash = Digest::SHA256.new
      (HUGE / C::BLOCK.bytesize).times { hash << C::BLOCK }
      hash.hexdigest
    end
  end

  # Each thing that a file can be sent from: what makes it, whether it goes again, and
  # the length that its request states.
  def self.sources(client, dir, file = FILE)
    size = file.bytesize
    out = {
      "bytes" => [-> { file }, true, size],
      "typed bytes" => [-> { client.binary.bytes(file, { "type" => "audio/x-take" }) }, true, size],
    }
    if H.has?("fs")
      path = File.join(dir, "take.wav")
      File.binwrite(path, file)
      out["a path"] = [-> { client.binary.path(path) }, true, size]
    end
    if H.has?("stream")
      out["a stream of its size"] = [-> { client.binary.stream(Source.new(file), { "size" => size }) }, false, size]
      out["a stream"] = [-> { client.binary.stream(Source.new(file)) }, false, nil]
    end
    out
  end

  # 64 MB in each thing that is read as it is sent.
  def self.huge_sources(client, dir)
    out = {}
    if H.has?("fs")
      path = File.join(dir, "huge.bin")
      File.open(path, "wb") { |file| (HUGE / C::BLOCK.bytesize).times { file.write(C::BLOCK) } }
      out["a path"] = -> { client.binary.path(path) }
    end
    if H.has?("stream")
      out["a stream of its size"] = -> { client.binary.stream(huge, { "size" => HUGE }) }
      out["a stream"] = -> { client.binary.stream(huge) }
    end
    out
  end

  # How many bytes of text were alive at most while a block ran, beside those before it.
  def self.grown
    alive = lambda do
      GC.start
      ObjectSpace.memsize_of_all(String)
    end
    before = alive.call
    most = 0
    watch = Thread.new do
      loop do
        sleep 0.05
        most = [most, alive.call - before].max
      end
    end
    yield
    most
  ensure
    watch&.kill
  end

  # Whether most of a few calls, each in a thread of its own, leave a context that their
  # stages saw, or the file they were given, where the collector cannot take it. One or
  # two may: it takes what a stale word of a stack names for held. Contexts that `held`
  # keeps are not looked for, and the file is none the less.
  def self.outliving?(client, make, held = nil, calls = 7)
    refs = nil
    hooked(client) { |_, ctx| held.nil? ? refs << WeakRef.new(ctx) : held << ctx }
    left = Array.new(calls) do
      refs = []
      Thread.new do
        file = make.call
        file = file.dup if file.is_a?(String)
        refs << WeakRef.new(file) unless file.nil?
        yield file
      end.join
      refs
    end
    GC.start
    calls < 2 * left.count { |of| of.any?(&:weakref_alive?) }
  end

  # Counts what each step of a call's pipeline sees.
  class Stages < ProjectNameBaseFeature
    NAMES = %w[PrePoint PreSpec PreRequest PreResponse PreResult PreDone PreUnexpected].freeze

    def initialize(&saw)
      super()
      @name = "stages"
      @saw = saw
    end

    NAMES.each { |name| define_method(name) { |ctx| @saw.call(name, ctx) } }
  end

  def self.hooked(client, &saw)
    client.get_utility.feature_add.call(client.get_root_ctx, Stages.new(&saw))
    client
  end

  # Runs the cases of a block one by one, and says at the end how many that were. A block
  # that this SDK cannot run says why, with its line at zero.
  def self.counted(suite, block, lacking, cases)
    ran = failed = 0
    (lacking.nil? ? cases : []).each_with_index do |(name, run), i|
      suite.define_method("test_#{block}_#{i.to_s.rjust(3, "0")}_#{name.gsub(/\W+/, "_")}") do
        ran += 1
        Timeout.timeout(60) { Dir.mktmpdir("binary-#{block}-") { |dir| instance_exec(dir, &run) } }
      rescue StandardError, Minitest::Assertion
        failed += 1
        raise
      end
    end
    Minitest.after_run do
      puts "binary: #{block} skipped, #{lacking}" unless lacking.nil?
      puts "binary: #{block} ran #{ran} case(s), #{failed} failed"
    end
  end

  # What the cases assert with.
  module Asserts
    F = ProjectNameBinaryFar
    H = ProjectNameBinarySupport

    # A request at a link holds these headers and no others, and nothing of the client's.
    def bare(got, *names)
      assert_equal [], got.headers.keys - ["host", "connection"] - names, "a request at a link carries more"
      all = got.path + JSON.generate(got.headers)
      assert_equal [], H::SECRETS.select { |secret| all.include?(secret) }, all
    end

    def refused(code, says = nil)
      err = H.refused { yield }
      assert_equal code, err.code, err.message
      assert_includes err.message, says unless says.nil?
      err
    end

    # Runs a call that is to end at once. A busy machine takes its time, so what the call
    # would wait for lasts twice as long as it may.
    def soon(seconds = 10)
      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      got = yield
      took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - began
      assert_operator took, :<, seconds, "it ended after #{took} s"
      got
    end

    def settle(why)
      100.times do
        return pass if yield
        sleep 0.02
      end
      flunk why
    end
  end
end
