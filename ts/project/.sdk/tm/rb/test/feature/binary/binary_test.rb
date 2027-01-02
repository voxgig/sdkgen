# ProjectName SDK binary feature test
#
# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity.

require "minitest/autorun"
require "socket"
require "json"
require "digest"
require "pathname"
require "zlib"
require "stringio"
require "timeout"
require "tmpdir"
require "fileutils"
require_relative "../../../ProjectName_sdk"
require_relative "../../runner"

class ProjectNameBinaryTest < Minitest::Test
  ETAG = '"v1"'
  SIZE = 70000

  @@ran = 0
  @@failed = 0

  Minitest.after_run do
    if nothing?
      puts "binary: skipped, this SDK declares no binary slot"
      ["", "store ", "arguments ", "resume ", "session ", "hardening ", "transport "].each do |block|
        puts "binary: #{block}ran 0 case(s), 0 failed"
      end
    elsif NOSLOT
      lacking("", ANY)
    else
      puts "binary: ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  # An SDK that declares no binary slot and no upload session has nothing to
  # drive: every block skips, and one line says why.
  def self.nothing?
    NOSLOT && ProjectNameBinarySessionTest::FOUND.empty?
  end

  # A block that needs what this SDK lacks is left out, and says so once, with
  # its counted line at zero.
  def self.lacking(block, why)
    at = "binary: " + (block.empty? ? "" : block + " ")
    puts at + "skipped, " + why
    puts at + "ran 0 case(s), 0 failed"
  end

  # Minitest's progress dots share stdout, so a line printed during a case
  # starts a line of its own.
  def self.say(line)
    puts "\n" + line
  end

  READ = "this SDK declares no binary slot to read"
  ANY = "this SDK declares no binary slot, only upload sessions"

  PROBE = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false } }))
  CONFIG = ProjectNameConfig.shared_config
  # Headers that state a transfer's length, range or condition.
  TRANSFER_HEADERS = %w[accept-encoding content-length if-match if-none-match if-range range].freeze
  # Headers that the client, a transfer, or a feature that is on, sends by itself.
  SET_HEADERS = (TRANSFER_HEADERS + %w[accept content-digest content-type cookie idempotency-key repr-digest
    traceparent user-agent x-client-id x-request-id x-span-id x-trace-id] +
    ((CONFIG["options"] || {})["headers"] || {}).keys.map(&:downcase)).freeze
  # The plugins this SDK was generated with, as the active feature holds them.
  PLUGINS = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false },
    "feature" => { "binary" => { "active" => true } } }))._binary.plugins.keys.sort

  def self.has?(plugin)
    PLUGINS.include?(plugin)
  end

  # The listener: one shared server; a case sets its fault and reads what arrived.
  class Net
    attr_reader :arrivals, :base
    attr_accessor :fault, :name, :points

    def initialize
      @arrivals = []
      @files = {}
      @fault = nil
      @name = "take.bin"
      @points = {}
      @held = []
      server = TCPServer.new("127.0.0.1", 0)
      @base = "http://127.0.0.1:#{server.addr[1]}"
      Thread.new do
        loop do
          sock = server.accept
          Thread.new(sock) do |s|
            begin
              serve(s)
            rescue StandardError
              nil
            end
          end
        end
      end
    end

    def reset
      @arrivals.clear
      @fault = nil
      @name = "take.bin"
      @held.each { |s| s.close rescue nil }
      @held.clear
    end

    def file(url)
      @files[url] ||= (0...SIZE).map { |i| (i * 7 + url.length) & 255 }.pack("C*")
    end

    def sha(alg, body)
      digest = alg == "sha-512" ? Digest::SHA512.digest(body) : Digest::SHA256.digest(body)
      "#{alg}=:#{[digest].pack('m0')}:"
    end

    def read_body(sock, headers)
      if headers["transfer-encoding"].to_s.downcase == "chunked"
        out = "".b
        loop do
          size = sock.gets("\r\n").to_s.strip.to_i(16)
          break if size == 0
          out << sock.read(size)
          sock.read(2)
        end
        sock.gets("\r\n")
        return out
      end
      length = headers["content-length"].to_i
      length > 0 ? sock.read(length).to_s.b : "".b
    end

    def answer(sock, status, headers, body)
      reason = { 200 => "OK", 206 => "Partial Content", 412 => "Precondition Failed" }[status] || "X"
      head = "HTTP/1.1 #{status} #{reason}\r\n" + headers.map { |k, v| "#{k}: #{v}\r\n" }.join +
        "connection: close\r\n\r\n"
      sock.write(head)
      sock.write(body) unless body.nil?
    end

    def serve(sock)
      method, url = sock.gets("\r\n").to_s.split(" ")
      url = url.to_s.split("?").first
      headers = {}
      while (line = sock.gets("\r\n")) && line != "\r\n"
        k, v = line.split(":", 2)
        headers[k.strip.downcase] = v.to_s.strip
      end
      # Node's server and nginx refuse a request that states both.
      if headers.key?("content-length") && headers.key?("transfer-encoding")
        answer(sock, 400, {}, nil)
        return sock.close
      end
      body = read_body(sock, headers)
      @arrivals << { "method" => method, "url" => url, "headers" => headers, "body" => body }

      if method != "GET"
        if (!headers["if-match"].nil? && headers["if-match"] != ETAG) || headers["if-none-match"] == "*"
          answer(sock, 412, { "content-type" => "application/json", "content-length" => 25 },
            '{"error":"precondition"}' + " ")
        else
          out = JSON.generate({ "id" => "p1" })
          answer(sock, 200, { "content-type" => "application/json", "etag" => '"v2"',
            "content-length" => out.bytesize }, out)
        end
        sock.close
        return
      end

      data = file(url)
      media = (@points[url] || {}).dig("response", "media") || "application/octet-stream"
      out = {
        "content-type" => @fault == "wrongtype" ? "text/html" : media,
        "etag" => ETAG,
        "accept-ranges" => "bytes",
        "content-disposition" => @name.match?(/\A[\x20-\x7e]*\z/) ?
          "attachment; filename=\"#{@name.gsub(/["\\]/) { |c| '\\' + c }}\"" :
          "attachment; filename*=UTF-8''" + @name.b.bytes.map { |b| format("%%%02X", b) }.join,
      }
      out["repr-digest"] = sha("sha-256", @fault == "corrupt" ? "x" : data) unless %w[nodigest sha512].include?(@fault)
      out["content-digest"] = sha("sha-512", data) if @fault == "sha512"

      range = headers["range"].to_s.match(/\Abytes=(\d*)-(\d*)\z/)
      if !range.nil? && @fault != "norange"
        start = range[1].empty? ? SIZE - range[2].to_i : range[1].to_i
        stop = range[1].empty? ? SIZE - 1 : [range[2].to_i, SIZE - 1].min
        if @fault == "badrange"
          start += 1
          stop += 1
        end
        part = data.byteslice(start, stop - start + 1)
        answer(sock, 206, out.merge("content-range" => "bytes #{start}-#{stop}/#{SIZE}",
          "content-length" => part.bytesize), part)
        sock.close
        return
      end

      if @fault == "gzip"
        io = StringIO.new("".b)
        gz = Zlib::GzipWriter.new(io)
        gz.write(data)
        gz.close
        zipped = io.string
        answer(sock, 200, out.merge("content-encoding" => "gzip", "content-length" => zipped.bytesize), zipped)
        sock.close
        return
      end

      if @fault == "chunked"
        answer(sock, 200, out, nil)
        sock.write(data)
        sock.close
        return
      end

      answer(sock, 200, out.merge("content-length" => data.bytesize), nil)
      if @fault == "stall"
        sock.write(data.byteslice(0, 1000))
        @held << sock
        return
      end
      sock.write(data)
      sock.close
    end
  end

  NET = Net.new

  # What a call on the point needs: its path parameters, and the fields its
  # selector requires.
  def self.params(point)
    out = {}
    (point["parts"] || []).each do |part|
      m = part.to_s.match(/\A\{(.+)\}\z/)
      out[m[1]] = "p1" unless m.nil?
    end
    ((point["args"] || {})["params"] || []).each do |param|
      out[param["name"]] = "p1" if param.is_a?(Hash) && param["name"].is_a?(String)
    end
    ((point["select"] || {})["exist"] || []).each { |key| out[key] = "p1" }
    out
  end

  # The arguments of an operation's call on the point, beside the extra given.
  def self.call_args(point, extra = {})
    action = (point["select"] || {})["$action"]
    params(point).merge(action.nil? ? {} : { "$action" => action }).merge(extra)
  end

  # What a slot's entity holds: what the endpoint requires, less each transfer header, and
  # less any other header sent by itself where the endpoint is its operation's only one.
  def self.held(slot)
    lone = points(CONFIG["entity"][slot["entity"]]["op"], slot["op"]).length == 1
    sent = ((slot["point"]["args"] || {})["header"] || [])
      .select { |arg| (lone ? SET_HEADERS : TRANSFER_HEADERS).include?((arg["orig"] || arg["name"]).to_s.downcase) }
    params(slot["point"]).except(*sent.map { |arg| arg["name"] })
  end

  def self.arm(ent, slot)
    ent.data_set(held(slot))
    ent.match_set(held(slot))
  end

  def self.url_of(point)
    "/" + (point["parts"] || []).map { |p| p.to_s.start_with?("{") ? "p1" : p }.join("/")
  end

  def self.accessors
    out = {}
    PROBE.public_methods(false).map(&:to_s).select { |m| m.match?(/\A[A-Z]/) }.each do |m|
      inst = begin
        PROBE.public_send(m)
      rescue StandardError
        nil
      end
      out[inst.get_name] = m if inst.respond_to?(:get_name) && CONFIG["entity"].key?(inst.get_name)
    end
    out
  end

  # An upload session entity: its raw append is the session's, not a slot.
  def self.session?(ent)
    ent.respond_to?(:resume)
  end

  def self.points(ops, opname)
    ((ops[opname] || {})["points"] || []).reject { |point| point["active"] == false }
  end

  def self.raw_binary?(side)
    (side || {})["kind"] == "raw" && (side || {})["binary"] == true
  end

  # The slots, as the generator defines them: an action's (or the entity's
  # own) raw binary load, and its raw binary upload by update, patch or create.
  # An unnamed upload beside no unnamed load is no slot: it is a session's
  # append, or a plain operation's body.
  def self.slots
    acc = accessors
    out = { "read" => [], "write" => [], "multipart" => [] }
    CONFIG["entity"].keys.sort.each do |ename|
      accessor = acc[ename]
      next if accessor.nil?
      ops = CONFIG["entity"][ename]["op"] || {}
      one = lambda do |opname, point|
        { "entity" => ename, "accessor" => accessor, "slot" => (point["select"] || {})["$action"] || "",
          "op" => opname, "point" => point }
      end
      reads = points(ops, "load").select { |point| raw_binary?(point["response"]) }.map { |p| one.call("load", p) }
      out["read"].concat(reads)
      written = []
      %w[update patch create].each do |opname|
        points(ops, opname).each do |point|
          slot = (point["select"] || {})["$action"] || ""
          next unless raw_binary?(point["body"]) && !written.include?(slot) &&
            (slot != "" || reads.any? { |r| r["slot"] == "" })
          written << slot
          out["write"] << one.call(opname, point)
        end
      end
      %w[create patch update].each do |opname|
        points(ops, opname).each do |point|
          body = point["body"] || {}
          if body["kind"] == "multipart" && (body["fields"] || []).any? { |f| f["binary"] == true }
            out["multipart"] << one.call(opname, point)
          end
        end
      end
    end
    out.transform_values { |found| found.select { |slot| reached?(slot) } }
  end

  # Whether a call reaches a slot's endpoint without a transfer header, for which the
  # suite has no value: else it is left out, by name. A call reaches its operation's
  # only endpoint, and the only one without an action, whatever it lacks.
  def self.reached?(slot)
    point = slot["point"]
    needed = (point["select"] || {})["exist"] || []
    header = ((point["args"] || {})["header"] || []).select { |arg| needed.include?(arg["name"]) }
      .map { |arg| (arg["orig"] || arg["name"]).to_s }
      .find { |wire| TRANSFER_HEADERS.include?(wire.downcase) }
    rivals = points(CONFIG["entity"][slot["entity"]]["op"], slot["op"])
      .count { |one| !slot["slot"].empty? || (one["select"] || {})["$action"].nil? }
    return true if header.nil? || rivals == 1
    puts "binary: #{slot['entity']}.#{slot['op']}#{slot['slot'].empty? ? '' : ':' + slot['slot']}" \
      " left out, its endpoint requires #{header}"
    false
  end

  # The listener finds a file by its route, to which a project may add a prefix.
  def self.client(opts = {}, sdkopts = {}, feature = {})
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => NET.base, "auth" => { "active" => false },
      "path" => { "prefix" => "", "suffix" => "" } }.merge(sdkopts)
      .merge("feature" => { "binary" => { "active" => true }.merge(opts) }.merge(feature))))
  end

  def self.handle(sdk, slot)
    ent = sdk.public_send(slot["accessor"])
    arm(ent, slot)
    [ent, slot["slot"].empty? ? ent.binary : ent.binary(slot["slot"])]
  end

  def self.refused
    yield
    raise "expected a refusal"
  rescue ProjectNameError => e
    e
  end

  # A transport that answers with the listener's headers and fewer bytes than
  # they declare, as a reader: the response stream of the transport contract.
  def self.short_fetch
    lambda do |url, fetchdef|
      res, err = ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef.reject { |k, _| k == "transfer" })
      return res, err unless err.nil?
      body = res.delete("body").to_s
      [res.merge("stream" => [body.byteslice(0, body.bytesize - 1)]), nil]
    end
  end

  # A transport that keeps each fetch definition it is handed, then sends it.
  def self.recording(defs)
    lambda do |url, fetchdef|
      defs << fetchdef
      ProjectNameUtilities::DefaultHttpFetch.call(url, fetchdef)
    end
  end

  # Every directory a case makes, removed when the run ends, pass or fail.
  TMPDIRS = []

  Minitest.after_run do
    TMPDIRS.each { |dir| FileUtils.rm_rf(dir) }
  end

  def self.tmpdir
    dir = Dir.mktmpdir("binary-test-")
    TMPDIRS << dir
    dir
  end

  def self.entries(dir)
    Dir.children(dir).sort
  end

  def self.read_cases(slot)
    label = "#{slot['entity']}.#{slot['op']}#{slot['slot'].empty? ? '' : ':' + slot['slot']}"
    url = url_of(slot["point"])
    out = []
    add = ->(name, run) { out << ["#{label}: #{name}", run] }

    add.call("bytes() reads the whole file, verified", lambda do |t|
      _, h = handle(client, slot)
      t.assert_equal NET.file(url), h.bytes
      info = h.info
      t.assert_equal SIZE, info["size"]
      t.assert_equal ETAG, info["etag"]
      t.assert_equal "take.bin", info["name"]
      t.assert_equal has?("digest"), info.dig("digest", "verified")
      t.assert_equal "identity", NET.arrivals[0]["headers"]["accept-encoding"]
    end)

    add.call("bytes() reads a range { start, length }", lambda do |t|
      _, h = handle(client, slot)
      t.assert_equal NET.file(url).byteslice(10, 5), h.bytes({ "range" => { "start" => 10, "length" => 5 } })
      t.assert_equal "bytes=10-14", NET.arrivals[0]["headers"]["range"]
      t.assert_equal({ "start" => 10, "end" => 14, "total" => SIZE }, h.info["range"])
    end)

    add.call("bytes() reads a range { last }", lambda do |t|
      _, h = handle(client, slot)
      t.assert_equal NET.file(url).byteslice(SIZE - 4, 4), h.bytes({ "range" => { "last" => 4 } })
    end)

    add.call("a range the server ignores is refused, unless taken whole", lambda do |t|
      NET.fault = "norange"
      _, h = handle(client, slot)
      t.assert_equal "binary_range_ignored",
        refused { h.bytes({ "range" => { "start" => 0, "length" => 4 } }) }.code
      t.assert_equal SIZE, h.bytes({ "range" => { "start" => 0, "length" => 4 }, "acceptWhole" => true }).bytesize
    end)

    add.call("a 206 for another range is refused", lambda do |t|
      NET.fault = "badrange"
      _, h = handle(client, slot)
      t.assert_equal "binary_truncated", refused { h.bytes({ "range" => { "start" => 0, "length" => 4 } }) }.code
    end)

    add.call("an invalid range is refused before any request", lambda do |t|
      _, h = handle(client, slot)
      t.assert_equal "binary_range_invalid", refused { h.bytes({ "range" => { "start" => -1, "length" => 4 } }) }.code
      t.assert_equal 0, NET.arrivals.length
    end)

    add.call("an undeclared media type is refused", lambda do |t|
      NET.fault = "wrongtype"
      _, h = handle(client, slot)
      t.assert_equal "binary_type_unexpected", refused { h.bytes }.code
    end)

    add.call("a compressed answer is refused", lambda do |t|
      NET.fault = "gzip"
      _, h = handle(client, slot)
      t.assert_equal "binary_type_unexpected", refused { h.bytes }.code
    end)

    add.call("fewer bytes than declared is a failed transfer", lambda do |t|
      _, h = handle(client({}, { "system" => { "fetch" => short_fetch } }), slot)
      t.assert_equal "binary_truncated", refused { h.bytes }.code
    end)

    add.call("past limit.buffer is refused in memory", lambda do |t|
      _, h = handle(client({}, { "limit" => { "buffer" => 100 } }), slot)
      t.assert_equal "binary_too_large", refused { h.bytes }.code
    end)

    add.call("past limit.buffer with no declared length is refused as it arrives", lambda do |t|
      NET.fault = "chunked"
      _, h = handle(client({}, { "limit" => { "buffer" => 100 } }), slot)
      t.assert_equal "binary_too_large", refused { h.bytes }.code
    end)

    add.call("a digest that does not match fails closed", lambda do |t|
      NET.fault = "corrupt"
      _, h = handle(client, slot)
      if has?("digest")
        t.assert_equal "binary_digest_mismatch", refused { h.bytes }.code
      else
        h.bytes
        t.assert_equal false, h.info.dig("digest", "verified")
      end
    end)

    add.call("a SHA-512 Content-Digest is verified", lambda do |t|
      NET.fault = "sha512"
      _, h = handle(client, slot)
      h.bytes
      t.assert_equal({ "algorithm" => "sha-512", "verified" => has?("digest") }, h.info["digest"])
    end)

    add.call("digest.required refuses a file with no digest", lambda do |t|
      NET.fault = "nodigest"
      _, h = handle(client({ "digest" => { "required" => true } }), slot)
      t.assert_equal "binary_digest_required", refused { h.bytes }.code
    end)

    add.call("read: false refuses before any request", lambda do |t|
      _, h = handle(client({ "read" => false }), slot)
      t.assert_equal "binary_denied", refused { h.bytes }.code
      if has?("fs")
        dir = tmpdir
        File.write(File.join(dir, "kept.bin"), "mine")
        t.assert_equal "binary_denied", refused { h.save(File.join(dir, "kept.bin")) }.code
      end
      t.assert_equal 0, NET.arrivals.length
    end)

    add.call("progress reports the count, and once at the end", lambda do |t|
      seen = []
      _, h = handle(client, slot)
      h.bytes(nil, { "progress" => ->(p) { seen << p } })
      t.refute_empty seen
      t.assert_equal({ "slot" => slot["slot"], "direction" => "read", "count" => SIZE, "total" => SIZE,
        "attempt" => 1, "restarted" => false }, seen.last)
    end)

    if has?("stream")
      add.call("stream() yields the file a chunk at a time", lambda do |t|
        _, h = handle(client, slot)
        reader = h.stream
        got = "".b
        reader.each { |chunk| got << chunk }
        t.assert_equal NET.file(url), got
        t.assert_equal SIZE, reader.info["size"]
      end)

      add.call("stream() fails on its last read when bytes are missing", lambda do |t|
        _, h = handle(client({}, { "system" => { "fetch" => short_fetch } }), slot)
        reader = h.stream
        t.assert_equal "binary_truncated", refused { reader.each { |_c| nil } }.code
      end)

      add.call("pipe() writes into a callable and an IO", lambda do |t|
        ent, h = handle(client, slot)
        got = "".b
        t.assert_same ent, h.pipe(->(chunk) { got << chunk })
        t.assert_equal NET.file(url), got
        io = StringIO.new("".b)
        h.pipe(io)
        t.assert_equal NET.file(url), io.string
      end)
    else
      add.call("stream() and pipe() name the stream plugin", lambda do |t|
        _, h = handle(client, slot)
        [refused { h.stream }, refused { h.pipe(->(_c) {}) }].each do |err|
          t.assert_equal "binary_feature_inactive", err.code
          t.assert_includes err.message, "stream plugin"
        end
      end)
    end

    if has?("fs")
      add.call("save() writes the file whole, owner-only, and never over one", lambda do |t|
        dir = tmpdir
        file = File.join(dir, "out.bin")
        ent, h = handle(client, slot)
        t.assert_same ent, h.save(file)
        t.assert_equal NET.file(url), File.binread(file)
        t.assert_equal 0o600, File.stat(file).mode & 0o777 unless Gem.win_platform?
        File.write(file, "mine")
        NET.arrivals.clear
        t.assert_equal "binary_exists", refused { h.save(file) }.code
        t.assert_equal "mine", File.read(file)
        t.assert_equal 0, NET.arrivals.length, "an existing file is refused before any request"
        h.save(file, { "overwrite" => true })
        t.assert_equal NET.file(url), File.binread(file)
        t.assert_equal [], entries(dir).select { |f| f.end_with?(".part") }
      end)

      [["save() takes a 255-byte name, its partial cut to fit", "#{'a' * 251}.bin"],
       ["save() takes a 255-byte name of multi-byte characters, its partial cut between them",
        "\u20ac" * 85]].each do |name, base|
        add.call(name, lambda do |t|
          dir = tmpdir
          file = File.join(dir, base)
          begin
            File.binwrite(file, "")
          rescue SystemCallError
            t.skip "the temporary directory cannot hold a 255-byte name"
          end
          File.delete(file)
          _, h = handle(client, slot)
          h.save(file)
          t.assert_equal NET.file(url), File.binread(file)
          t.assert_equal [base.b], entries(dir).map(&:b)
        end)
      end

      add.call("save() never writes through a link", lambda do |t|
        dir = tmpdir
        aim = File.join(dir, "aim.txt")
        File.write(aim, "kept")
        link = File.join(dir, "link.bin")
        begin
          File.symlink(aim, link)
        rescue NotImplementedError, SystemCallError
          next
        end
        _, h = handle(client, slot)
        t.assert_equal "binary_path_refused", refused { h.save(link, { "overwrite" => true }) }.code
        t.assert_equal "kept", File.read(aim)
        t.assert_equal 0, NET.arrivals.length, "a link is refused before any request"
      end)

      add.call("a failed save leaves no partial file", lambda do |t|
        dir = tmpdir
        _, h = handle(client({}, { "system" => { "fetch" => short_fetch } }), slot)
        t.assert_equal "binary_truncated", refused { h.save(File.join(dir, "x.bin")) }.code
        t.assert_equal [], entries(dir)
      end)

      add.call("an undeclared length past size.max fails, and leaves no partial file", lambda do |t|
        NET.fault = "chunked"
        dir = tmpdir
        _, h = handle(client({ "size" => { "max" => 100 } }), slot)
        t.assert_equal "binary_too_large", refused { h.save(File.join(dir, "x.bin")) }.code
        t.assert_equal [], entries(dir)
      end)

      add.call("a cancelled save leaves no partial file", lambda do |t|
        NET.fault = "stall"
        dir = tmpdir
        cancelled = false
        _, h = handle(client, slot)
        err = refused do
          h.save(File.join(dir, "x.bin"), nil, { "signal" => -> { cancelled },
            "progress" => ->(_p) { cancelled = true } })
        end
        t.assert_equal "request_aborted", err.code
        t.assert_equal [], entries(dir)
      end)

      [["../../etc/passwd", "passwd"], ["/abs/x.wav", "x.wav"], ["C:\\dir\\y.wav", "y.wav"],
        ["CON.wav", "_CON.wav"], ["a\u0001b\r\n.wav", "ab.wav"], ["..", nil]].each do |given, expected|
        add.call("save_into() makes the name #{given.inspect} safe", lambda do |t|
          NET.name = given
          dir = tmpdir
          _, h = handle(client, slot)
          if expected.nil?
            t.assert_equal "binary_path_refused", refused { h.save_into(dir) }.code
            h.save_into(dir, { "name" => "mine.bin" })
            t.assert_equal ["mine.bin"], entries(dir)
          else
            h.save_into(dir)
            t.assert_equal [expected], entries(dir)
            t.assert_equal NET.file(url), File.binread(File.join(dir, expected))
          end
        end)
      end
    else
      add.call("save() and save_into() name the fs plugin", lambda do |t|
        _, h = handle(client, slot)
        [refused { h.save("x") }, refused { h.save_into(".") }].each do |err|
          t.assert_equal "binary_feature_inactive", err.code
          t.assert_includes err.message, "fs plugin"
        end
      end)
    end

    out
  end

  def self.write_cases(slot)
    label = "#{slot['entity']}.#{slot['op']}#{slot['slot'].empty? ? '' : ':' + slot['slot']}"
    content = "RIFF\x00\xFF".b + label.b + "\r\n--".b
    out = []
    add = ->(name, run) { out << ["#{label}: #{name}", run] }

    add.call("put() sends bytes and answers the entity", lambda do |t|
      sdk = client
      ent, h = handle(sdk, slot)
      t.assert_same ent, h.put(sdk.binary.bytes(content))
      t.assert_equal content, NET.arrivals[0]["body"]
      t.assert_equal '"v2"', h.info["etag"]
    end)

    add.call("info() outlives a collection while the entity lives, and no record is kept", lambda do |t|
      sdk = client
      ent, h = handle(sdk, slot)
      h.put(sdk.binary.bytes(content))
      3.times { GC.start(full_mark: true, immediate_sweep: true) }
      t.assert_equal '"v2"', h.info["etag"]
      t.assert_same ent, ent
      mine = sdk._binary.instance_variable_get(:@mine)
      t.assert_kind_of ObjectSpace::WeakMap, mine, "the feature holds its transfer records strongly"
    end)

    add.call("a string is content, never a path", lambda do |t|
      _, h = handle(client, slot)
      h.put("/etc/passwd")
      t.assert_equal "/etc/passwd", NET.arrivals[0]["body"]
    end)

    add.call("put() is conditional", lambda do |t|
      sdk = client
      _, h = handle(sdk, slot)
      t.assert_equal 412, refused { h.put(sdk.binary.bytes(content), { "ifMatch" => '"other"' }) }.status
      h.put(sdk.binary.bytes(content), { "ifMatch" => ETAG })
      t.assert_equal ETAG, NET.arrivals[1]["headers"]["if-match"]
      t.assert_equal 412, refused { h.put(sdk.binary.bytes(content), { "ifNoneMatch" => "*" }) }.status
    end)

    add.call("write: false refuses before any request, by handle and by operation", lambda do |t|
      sdk = client({ "write" => false })
      ent, h = handle(sdk, slot)
      t.assert_equal "binary_denied", refused { h.put(sdk.binary.bytes(content)) }.code
      t.assert_equal "binary_denied", refused {
        ent.public_send(slot["op"], call_args(slot["point"], "$body" => sdk.binary.bytes(content)))
      }.code
      t.assert_equal 0, NET.arrivals.length
    end)

    if has?("digest")
      add.call("put() sends a digest of the content", lambda do |t|
        sdk = client
        _, h = handle(sdk, slot)
        h.put(sdk.binary.bytes(content), { "digest" => "sha-256" })
        t.assert_equal NET.sha("sha-256", content), NET.arrivals[0]["headers"]["repr-digest"]
      end)
    end

    if has?("fs")
      add.call("put() streams a file named in code", lambda do |t|
        file = File.join(tmpdir, "up.bin")
        File.binwrite(file, content)
        sdk = client
        _, h = handle(sdk, slot)
        seen = []
        h.put(sdk.binary.path(file), nil, { "progress" => ->(p) { seen << p } })
        t.assert_equal content, NET.arrivals[0]["body"]
        t.assert_equal content.bytesize.to_s, NET.arrivals[0]["headers"]["content-length"]
        t.assert_equal content.bytesize, seen.last["count"]
      end)

      add.call("a failed upload of a file carries neither its bytes nor its path", lambda do |t|
        file = File.join(tmpdir, "secret-name.bin")
        File.binwrite(file, content)
        sdk = client
        _, h = handle(sdk, slot)
        err = refused { h.put(sdk.binary.path(file), { "ifMatch" => '"other"' }) }
        text = err.to_json + err.message + err.inspect + err.full_message
        t.refute_includes text, label
        t.refute_includes text, "secret-name"
      end)
    else
      add.call("binary.path() names the fs plugin", lambda do |t|
        err = refused { client.binary.path("x") }
        t.assert_equal "binary_feature_inactive", err.code
        t.assert_includes err.message, "fs plugin"
      end)
    end

    if has?("fs")
      add.call("a file that holds no bytes arrives with a length of zero", lambda do |t|
        file = File.join(tmpdir, "empty.bin")
        File.binwrite(file, "")
        sdk = client
        _, h = handle(sdk, slot)
        h.put(sdk.binary.path(file))
        sent = NET.arrivals[0]
        t.assert_equal ["", "0"], [sent["body"], sent["headers"]["content-length"]]
      end)

      add.call("a file upload is marked a transfer, with a reopen for another attempt", lambda do |t|
        file = File.join(tmpdir, "again.bin")
        File.binwrite(file, content)
        defs = []
        sdk = client({}, { "system" => { "fetch" => recording(defs) } })
        _, h = handle(sdk, slot)
        h.put(sdk.binary.path(file))
        t.assert_equal "write", defs[0]["transfer"]["direction"]
        t.assert_respond_to defs[0]["reopen"], :call
        t.assert_equal content, defs[0]["reopen"].call.read
      end)
    end

    if has?("stream")
      add.call("put() streams a source once, and refuses it spent", lambda do |t|
        sdk = client
        _, h = handle(sdk, slot)
        src = sdk.binary.stream([content.byteslice(0, 3), content.byteslice(3..)])
        h.put(src)
        t.assert_equal content, NET.arrivals[0]["body"]
        t.assert_equal "binary_source_spent", refused { h.put(src) }.code
      end)

      add.call("a stream that holds no bytes arrives with a length of zero", lambda do |t|
        sdk = client
        _, h = handle(sdk, slot)
        h.put(sdk.binary.stream([], { "size" => 0 }))
        sent = NET.arrivals[0]
        t.assert_equal ["", "0"], [sent["body"], sent["headers"]["content-length"]]
      end)

      add.call("a streamed upload is marked a transfer, with no reopen", lambda do |t|
        defs = []
        sdk = client({}, { "system" => { "fetch" => recording(defs) } })
        _, h = handle(sdk, slot)
        h.put(sdk.binary.stream([content]))
        t.assert_equal "write", defs[0]["transfer"]["direction"]
        t.assert_equal slot["slot"], defs[0]["transfer"]["slot"]
        t.assert_nil defs[0]["reopen"]
      end)

      add.call("a stream source past limit.buffer still moves, unbuffered", lambda do |t|
        sdk = client({}, { "limit" => { "buffer" => 1024 } })
        _, h = handle(sdk, slot)
        h.put(sdk.binary.stream(Enumerator.new { |y| 64.times { |i| y << ([i] * 512).pack("C*") } }))
        t.assert_equal 64 * 512, NET.arrivals[0]["body"].bytesize
        t.assert_equal 63, NET.arrivals[0]["body"].getbyte(64 * 512 - 1)
      end)

      add.call("a source that fails mid-send under its transfer limits reports its own error", lambda do |t|
        sdk = client({ "idle" => 5000, "connect" => 5000 })
        _, h = handle(sdk, slot)
        src = sdk.binary.stream(Enumerator.new do |y|
          y << ("\0" * 65536).b
          raise "the source broke mid-send"
        end)
        err = begin
          h.put(src)
          nil
        rescue StandardError => e
          e
        end
        # The listener records the cut request late; a later case must not see it.
        deadline = Time.now + 5
        sleep 0.01 while NET.arrivals.empty? && Time.now < deadline
        NET.arrivals.clear
        t.refute_nil err, "the upload succeeded"
        t.assert_equal "binary_source_refused", err.code
        t.refute_includes err.message + err.to_json, "the source broke mid-send"
      end)
    else
      add.call("binary.stream() names the stream plugin", lambda do |t|
        err = refused { client.binary.stream([]) }
        t.assert_equal "binary_feature_inactive", err.code
        t.assert_includes err.message, "stream plugin"
      end)
    end

    out
  end

  def self.multipart_cases(slot)
    action = (slot["point"]["select"] || {})["$action"]
    label = "#{slot['entity']}.#{slot['op']}#{action.nil? ? '' : ':' + action}"
    field = slot["point"]["body"]["fields"].find { |f| f["binary"] == true }
    content = "part\x00\xFF".b + label.b
    [["#{label}: a multipart body carries its file part", lambda do |t|
      sdk = client
      src = if has?("fs")
              file = File.join(tmpdir, "part.bin")
              File.binwrite(file, content)
              sdk.binary.path(file, { "type" => "application/octet-stream" })
            elsif has?("stream")
              sdk.binary.stream([content], { "name" => "part.bin" })
            else
              sdk.binary.bytes(content, { "name" => "part.bin" })
            end
      sdk.public_send(slot["accessor"]).public_send(slot["op"], call_args(slot["point"], field["name"] => src))
      body = NET.arrivals[0]["body"]
      t.assert_includes body, 'filename="part.bin"'.b
      t.assert_includes body, content
    end]]
  end

  FOUND = slots

  # An SDK built with every feature need not declare a binary slot; the binary
  # lane requires the `ran` line, so a skip there still fails it.
  NOSLOT = FOUND.values.all?(&:empty?)
  (FOUND["read"] + FOUND["write"]).each { |s| NET.points[url_of(s["point"])] ||= s["point"] }
  CASES = FOUND["read"].flat_map { |s| read_cases(s) } +
    FOUND["write"].flat_map { |s| write_cases(s) } +
    FOUND["multipart"].flat_map { |s| multipart_cases(s) }

  def test_this_sdk_has_a_binary_slot_to_drive
    skip "this SDK declares no binary slot" if NOSLOT
    refute_empty CASES, "no binary slot was found"
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_binary_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      @@ran += 1
      NET.reset
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# The same handle in test mode, against the test feature's byte store: no
# listener, every slot seeded or written through the feature itself.
class ProjectNameBinaryStoreTest < Minitest::Test
  STORE = 1000
  T = ProjectNameBinaryTest

  @@ran = 0
  @@failed = 0

  Minitest.after_run do
    if T.nothing?
      nil
    elsif T::FOUND["read"].empty?
      T.lacking("store", T::READ)
    else
      puts "binary: store ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  def self.seeded(slot)
    (0...STORE).map { |i| (i * 13 + slot["slot"].length) & 255 }.pack("C*")
  end

  # A test client whose slot holds the seed, served as the point declares.
  def self.offline(slot, extra = {}, net = {}, features = {})
    media = (slot["point"]["response"] || {})["media"] || (slot["point"]["body"] || {})["media"] ||
      "application/octet-stream"
    ProjectNameSDK.test({
      "entity" => { slot["entity"] => { "p1" => T.params(slot["point"]) } },
      "binary" => { slot["entity"] => { "p1" => { (slot["slot"].empty? ? "$body" : slot["slot"]) =>
        { "data" => seeded(slot).bytes, "type" => media }.merge(extra) } } },
      "net" => net,
    }, ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true } }.merge(features) }))
  end

  def self.cases
    out = []
    add = ->(slot, name, run) { out << ["#{slot['entity']}:#{slot['slot'].empty? ? '(unnamed)' : slot['slot']}: #{name}", run] }
    T::FOUND["read"].each do |slot|
      add.call(slot, "bytes() reads the seeded slot, verified where it can be", lambda do |t|
        _, h = T.handle(offline(slot), slot)
        t.assert_equal seeded(slot), h.bytes
        info = h.info
        t.assert_equal STORE, info["size"]
        t.assert_match(/\A"[0-9a-f]{32}"\z/, info["etag"])
        t.assert_equal T.has?("digest"), info.dig("digest", "verified")
      end)
      add.call(slot, "bytes() reads a range of each form", lambda do |t|
        _, h = T.handle(offline(slot), slot)
        t.assert_equal seeded(slot).byteslice(10, 5), h.bytes({ "range" => { "start" => 10, "length" => 5 } })
        t.assert_equal({ "start" => 10, "end" => 14, "total" => STORE }, h.info["range"])
        t.assert_equal seeded(slot).byteslice(STORE - 4, 4), h.bytes({ "range" => { "last" => 4 } })
      end)
      add.call(slot, "ifMatch reads the version named, and refuses another", lambda do |t|
        _, h = T.handle(offline(slot), slot)
        h.bytes
        etag = h.info["etag"]
        t.assert_equal seeded(slot), h.bytes({ "ifMatch" => etag })
        t.assert_equal 412, T.refused { h.bytes({ "ifMatch" => '"other"' }) }.status
      end)
      add.call(slot, "a seeded digest that does not match fails closed", lambda do |t|
        _, h = T.handle(offline(slot, { "digest" => T::NET.sha("sha-256", "not the content") }), slot)
        if T.has?("digest")
          t.assert_equal "binary_digest_mismatch", T.refused { h.bytes }.code
        else
          h.bytes
          t.assert_equal false, h.info.dig("digest", "verified")
        end
      end)
      if T.has?("stream")
        add.call(slot, "stream() and pipe() read the slot", lambda do |t|
          _, h = T.handle(offline(slot), slot)
          got = "".b
          h.stream.each { |chunk| got << chunk }
          t.assert_equal seeded(slot), got
          piped = "".b
          h.pipe(->(chunk) { piped << chunk })
          t.assert_equal seeded(slot), piped
        end)
      end
      if T.has?("fs")
        add.call(slot, "save() writes the slot to a file", lambda do |t|
          ent, h = T.handle(offline(slot), slot)
          file = File.join(T.tmpdir, "saved.bin")
          t.assert_same ent, h.save(file)
          t.assert_equal seeded(slot), File.binread(file)
        end)
      end
    end

    T::FOUND["write"].each do |slot|
      read = T::FOUND["read"].find { |r| r["entity"] == slot["entity"] && r["slot"] == slot["slot"] }
      next if read.nil?
      content = "stored\x00\xFF".b + slot["slot"].b
      stored = lambda do |sdk|
        ent, h = T.handle(sdk, slot)
        ent.match_set(T.held(read).merge(T.held(slot)))
        h
      end
      add.call(slot, "put() stores what bytes() then reads, under its conditions", lambda do |t|
        sdk = offline(read)
        h = stored.call(sdk)
        h.bytes
        before = h.info["etag"]
        t.assert_equal 412, T.refused { h.put(sdk.binary.bytes(content), { "ifMatch" => '"other"' }) }.status
        t.assert_equal 412, T.refused { h.put(sdk.binary.bytes(content), { "ifNoneMatch" => "*" }) }.status
        h.put(sdk.binary.bytes(content), { "ifMatch" => before })
        t.refute_equal before, h.info["etag"], "the stored version did not change"
        t.assert_equal content, h.bytes
      end)
      add.call(slot, "a fault inside a body strikes the next read, not the answer to a put()", lambda do |t|
        sdk = offline(read, {}, { "body" => { "cut" => { "after" => 3, "times" => 1 } } },
          { "binary" => { "active" => true, "attempts" => 1 }, "retry" => { "active" => false } })
        h = stored.call(sdk)
        h.put(sdk.binary.bytes(content))
        t.assert_equal "binary_truncated", T.refused { h.bytes }.code
        t.assert_equal content, h.bytes
      end)
      if T.has?("digest")
        add.call(slot, "put() with a digest is checked by the store", lambda do |t|
          sdk = offline(read)
          h = stored.call(sdk)
          h.put(sdk.binary.bytes(content), { "digest" => "sha-256" })
          t.assert_equal content, h.bytes
        end)
      end
      if T.has?("stream")
        add.call(slot, "put() of a stream source stores it whole", lambda do |t|
          sdk = offline(read)
          h = stored.call(sdk)
          h.put(sdk.binary.stream([content.byteslice(0, 3), content.byteslice(3..)]))
          t.assert_equal content, h.bytes
        end)
        add.call(slot, "put() of a source that reads from the same client stores it whole", lambda do |t|
          sdk = offline(read)
          h = stored.call(sdk)
          copied = Enumerator.new do |y|
            y << stored.call(sdk).bytes
            y << content
          end
          Timeout.timeout(20) { h.put(sdk.binary.stream(copied)) }
          t.assert_equal seeded(read) + content, h.bytes
        end)
      end
    end

    (T.has?("stream") && !T::FOUND["read"].empty? ? T::FOUND["multipart"] : []).each do |slot|
      field = slot["point"]["body"]["fields"].find { |f| f["binary"] == true }["name"]
      add.call(slot, "a file part whose source writes with the same client is stored whole", lambda do |t|
        sdk = ProjectNameSDK.test({ "entity" => { slot["entity"] => { "p1" => T.params(slot["point"]) } } },
          ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true } } }))
        write = lambda do |chunks|
          src = sdk.binary.stream(chunks, { "name" => "part.bin" })
          sdk.public_send(slot["accessor"]).public_send(slot["op"], T.call_args(slot["point"], field => src))
        end
        copied = Enumerator.new do |y|
          y << "whole "
          write.call(["other"])
          y << "part"
        end
        made = Timeout.timeout(20) { write.call(copied) }
        store = sdk.features.find { |f| f.get_name == "test" }.slots
        t.assert_equal 10, store[slot["entity"]][made.data_get["id"]][field]["size"]
      end)
    end
    out
  end

  CASES = cases

  def test_this_sdk_has_a_slot_to_store
    skip "this SDK declares no binary slot" if T::NOSLOT
    assert(!CASES.empty? || T::FOUND["read"].empty?, "no binary slot was found")
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_store_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      @@ran += 1
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# Each call through a slot's handle takes the query, header and cookie
# arguments of its endpoint from the entity's match. The transport is scripted:
# it keeps what each request carried of them.
class ProjectNameBinaryArgumentsTest < Minitest::Test
  T = ProjectNameBinaryTest
  FILE = ("FILE-" + "z" * 995).b

  @@ran = 0
  @@failed = 0

  # A value of its own for the nth argument, where its type is a plain one.
  def self.plain_value(arg, n)
    { "STRING" => "a#{n}", "ANY" => "a#{n}", "INTEGER" => 10 + n, "NUMBER" => 10 + n,
      "BOOLEAN" => true }[arg["type"].to_s.gsub(/[^A-Z]/, "")]
  end

  def self.declared(point, *kinds)
    kinds.flat_map { |kind| ((point || {})["args"] || {})[kind] || [] }
  end

  def self.required(point)
    ((point || {})["select"] || {})["exist"] || []
  end

  # The arguments an endpoint takes outside its path that hold one plain value,
  # each by a name no other one has.
  def self.slot_args(point)
    out = []
    names = declared(point, *%w[params query header cookie]).map { |arg| arg["name"] }
    %w[query header cookie].each do |kind|
      declared(point, kind).each do |arg|
        wire = (arg["orig"] || arg["name"]).to_s
        value = plain_value(arg, out.length)
        next if value.nil? || names.count(arg["name"]) > 1
        next if kind == "header" && T::SET_HEADERS.include?(wire.downcase)
        out << { "kind" => kind, "name" => arg["name"], "wire" => wire, "value" => value,
          "needed" => required(point).include?(arg["name"]) }
      end
    end
    out
  end

  def self.changed(arg)
    value = arg["value"]
    arg.merge("value" => value == true ? value : value + (value.is_a?(Integer) ? 100 : "x"))
  end

  def self.named(args)
    args.to_h { |arg| [arg["name"], arg["value"]] }
  end

  # What a request carries under any name of these arguments, and what it is to.
  def self.carried(url, headers, args)
    out = []
    note = lambda do |kind, name, value|
      key = ->(one) { kind == "header" ? one.downcase : one }
      next if kind == "header" && T::SET_HEADERS.include?(key.call(name))
      known = args.flat_map { |arg| [key.call(arg["name"]), key.call(arg["wire"])] }
      out << "#{kind} #{key.call(name)}=#{value}" if known.include?(key.call(name))
    end
    URI.decode_www_form(URI.parse(url).query.to_s).each { |name, value| note.call("query", name, value) }
    (headers || {}).each do |name, value|
      note.call("header", name, value)
      next unless name.downcase == "cookie"
      value.split(/; */).each { |pair| note.call("cookie", *pair.split("=", 2)) }
    end
    out.sort
  end

  def self.expected(args)
    args.map do |arg|
      "#{arg['kind']} #{arg['kind'] == 'header' ? arg['wire'].downcase : arg['wire']}=#{arg['value']}"
    end.sort
  end

  # The slot's handle on an entity that holds `match` alone, and what each
  # request carried. A read is cut short at each of `cuts` in turn, or answered
  # by a record.
  def self.opened(slot, args, match, opts: {}, params: {}, feature: {}, cuts: [], record: false)
    hard = ProjectNameBinaryHardeningTest
    sent = []
    left = cuts.dup
    fetch = lambda do |url, fetchdef|
      sent << carried(url, fetchdef["headers"], args)
      next [hard.json('{"id":"p1"}'), nil] if record || slot["op"] != "load"
      range = ProjectNameUtilities.header_value(fetchdef["headers"], "range").match(/\Abytes=(\d+)-(\d+)\z/)
      start = range.nil? ? 0 : range[1].to_i
      part = FILE[start..(range.nil? ? -1 : range[2].to_i)]
      headers = { "content-type" => slot.dig("point", "response", "media") || "application/octet-stream",
        "content-length" => part.bytesize.to_s, "etag" => '"v1"' }
      unless range.nil?
        headers["content-range"] = "bytes #{start}-#{start + part.bytesize - 1}/#{FILE.bytesize}"
      end
      [hard.answer(range.nil? ? 200 : 206, headers, part[0, left.shift || part.bytesize]), nil]
    end
    sdk = T.client(opts, { "base" => "http://api.test", "params" => params, "system" => { "fetch" => fetch } }, feature)
    ent = sdk.public_send(slot["accessor"])
    ent.match_set(match)
    h = slot["slot"].empty? ? ent.binary : ent.binary(slot["slot"])
    call = lambda do |ctrl = nil|
      slot["op"] == "load" ? h.bytes(nil, ctrl) : h.put(sdk.binary.bytes(FILE), nil, ctrl)
    end
    [sent, ent, h, call]
  end

  # The slots that take one, where no other endpoint of the operation serves the slot.
  ARGUED = (T::FOUND["read"] + T::FOUND["write"]).map { |slot| [slot, slot_args(slot["point"])] }.select do |slot, args|
    points = T.points(T::CONFIG["entity"][slot["entity"]]["op"], slot["op"])
    !args.empty? && points.one? { |point| ((point["select"] || {})["$action"] || "") == slot["slot"] }
  end

  CASES = []

  ARGUED.each do |slot, args|
    ops = T::CONFIG["entity"][slot["entity"]]["op"]
    needed = args.select { |arg| arg["needed"] }
    others = args.map { |arg| changed(arg) }
    matching = ->(given) { T.held(slot).merge(named(given)) }
    add = lambda do |name, run|
      CASES << ["#{slot['entity']}.#{slot['op']}:#{slot['slot'].empty? ? '(unnamed)' : slot['slot']}: #{name}", run]
    end

    add.call("each argument the match holds is sent once, by its own name", lambda do |t|
      sent, _, h, call = opened(slot, args, matching.call(args))
      call.call
      if slot["op"] == "load"
        h.bytes({ "range" => { "start" => 0, "length" => 5 } })
        h.stream.each { |_chunk| nil } if T.has?("stream")
      end
      times = slot["op"] == "load" ? (T.has?("stream") ? 3 : 2) : 1
      t.assert_equal [expected(args)] * times, sent
    end)

    add.call("an argument the match leaves out is not sent", lambda do |t|
      sent, _, _, call = opened(slot, args, matching.call(needed))
      call.call
      t.assert_equal [expected(needed)], sent
    end)

    names = declared(slot["point"], *%w[params query header cookie]).map { |arg| arg["name"] }
    renamed = args.reject { |arg| names.include?(arg["wire"]) }
    unless renamed.empty?
      add.call("the match may hold an argument by the name it is sent under", lambda do |t|
        match = matching.call(args)
        renamed.each do |arg|
          match.delete(arg["name"])
          match[arg["wire"]] = arg["value"]
        end
        sent, _, _, call = opened(slot, args, match)
        call.call
        t.assert_equal [expected(args)], sent
      end)
    end

    add.call("a call leaves the match as it was, and the next one sends what it then holds", lambda do |t|
      sent, ent, _, call = opened(slot, args, matching.call(args))
      2.times { call.call }
      t.assert_equal matching.call(args), ent.match_get
      ent.match_set(matching.call(others))
      call.call
      t.assert_equal [expected(args), expected(args), expected(others)], sent
    end)

    header = args.find { |arg| arg["kind"] == "header" }
    unless header.nil?
      add.call("a header the call passes itself is sent instead", lambda do |t|
        sent, _, _, call = opened(slot, args, matching.call(args))
        call.call({ "headers" => { header["wire"] => "own" } })
        own = args.map { |arg| arg.equal?(header) ? arg.merge("value" => "own") : arg }
        t.assert_equal [expected(own)], sent
      end)
    end

    # The client's params are strings and numbers.
    query = args.select { |arg| arg["kind"] == "query" && arg["value"] != true }
    unless query.empty?
      add.call("the match comes before the client's params, which give what it lacks", lambda do |t|
        params = named(query.map { |arg| changed(arg) })
        sent, ent, _, call = opened(slot, args, matching.call(args), params: params)
        call.call
        ent.match_set(matching.call(args).reject { |name, _| params.key?(name) })
        call.call
        given = args.map { |arg| query.include?(arg) ? changed(arg) : arg }
        t.assert_equal [expected(args), expected(given)], sent
      end)
    end

    # An operation's only endpoint is taken whatever the match lacks.
    if !needed.empty? && !slot["slot"].empty? && T.points(ops, slot["op"]).length > 1
      add.call("a required argument the match lacks stops the call before a request", lambda do |t|
        match = matching.call(args)
        match.delete(needed.last["name"])
        sent, _, _, call = opened(slot, args, match)
        t.assert_equal "point_no_match", T.refused { call.call }.code
        t.assert_empty sent
      end)
    end

    plain = T.points(ops, "load").find do |point|
      (point["select"] || {})["$action"].nil? && (point["response"] || {})["binary"] != true
    end
    shared = args.select do |arg|
      !required(plain).include?(arg["name"]) && declared(plain, arg["kind"]).any? { |one| one["name"] == arg["name"] }
    end
    unless shared.empty?
      add.call("the entity's own load takes them from its call alone", lambda do |t|
        sent, ent = opened(slot, shared, matching.call(args), record: true)
        ent.load(T.params(plain))
        ent.load(T.params(plain).merge(named(shared)))
        t.assert_equal [[], expected(shared)], sent
      end)
    end

    # What every call gives, each a value of its type where that is a plain one.
    every = declared(slot["point"], *%w[params query header cookie])
      .select { |arg| T.held(slot).key?(arg["name"]) }
      .map { |arg| { "name" => arg["name"], "value" => plain_value(arg, 0) } }
    unless (T::CONFIG["feature"] || {})["validate"].nil? || every.any? { |arg| arg["value"].nil? }
      add.call("validate passes what the match holds, strict or not", lambda do |t|
        [false, true].each do |strict|
          sent, _, _, call = opened(slot, args, matching.call(every + args),
            feature: { "validate" => { "active" => true, "strict" => strict } })
          call.call
          t.assert_equal [expected(args)], sent
        end
      end)
    end

    next unless slot["op"] == "load" && T.has?("fs") && T.has?("resume")
    add.call("a save that is resumed sends them on each request, from a kept token too", lambda do |t|
      file = File.join(T.tmpdir, "args.bin")
      sent, _, h = opened(slot, args, matching.call(args), cuts: [400])
      h.save(file)
      t.assert_equal FILE, File.binread(file)
      t.assert_equal [expected(args)] * 2, sent

      File.delete(file)
      _, _, h = opened(slot, args, matching.call(args), opts: { "attempts" => 1 }, cuts: [400])
      token = T.refused { h.save(file, { "keepPartial" => true }) }.resume
      sent, _, h = opened(slot, args, matching.call(args))
      h.save(file, { "resume" => token })
      t.assert_equal FILE, File.binread(file)
      t.assert_equal [expected(args)], sent
    end)
  end

  Minitest.after_run do
    if T.nothing?
      nil
    elsif CASES.empty?
      T.lacking("arguments", "this SDK declares no binary slot that takes an argument outside its path")
    else
      puts "binary: arguments ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_arguments_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      @@ran += 1
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# A broken save() asked again from where it stopped, against a listener that
# cuts its answers, ignores a range, changes its file or lies about it; and
# the same loop against the test feature's store and its simulated faults.
class ProjectNameBinaryResumeTest < Minitest::Test
  T = ProjectNameBinaryTest
  SIZE = 70000

  @@ran = 0
  @@failed = 0

  PLAN = { "cuts" => [], "version" => 1, "weak" => false, "norange" => false, "lie" => false,
    "retagAfter" => nil, "unsized" => false, "shortRange" => 0, "starShort" => nil, "nodigest" => false }
  GETS = []
  READ = T::FOUND["read"].first
  MEDIA = (READ.nil? ? nil : READ.dig("point", "response", "media")) || "application/octet-stream"

  def self.version(v)
    (0...SIZE).map { |i| (i * 7 + v * 31) & 255 }.pack("C*")
  end

  def self.tag(v)
    (PLAN["weak"] ? "W/" : "") + "\"r#{v}\""
  end

  def self.reset
    GETS.clear
    PLAN.merge!("cuts" => [], "version" => 1, "weak" => false, "norange" => false, "lie" => false,
      "retagAfter" => nil, "unsized" => false, "shortRange" => 0, "starShort" => nil, "nodigest" => false)
  end

  SERVER = TCPServer.new("127.0.0.1", 0)
  BASE = "http://127.0.0.1:#{SERVER.addr[1]}"
  LOCK = Mutex.new

  def self.serve(sock)
    sock.gets("\r\n")
    headers = {}
    while (line = sock.gets("\r\n")) && line != "\r\n"
      k, v = line.split(":", 2)
      headers[k.strip.downcase] = v.to_s.strip
    end
    cut = nil
    status = 200
    out = {}
    part = nil
    chunked = false
    LOCK.synchronize do
      GETS << headers
      PLAN["version"] = 2 if !PLAN["retagAfter"].nil? && PLAN["retagAfter"] < GETS.length
      body = version(PLAN["version"])
      out = { "content-type" => MEDIA, "etag" => tag(PLAN["version"]), "accept-ranges" => "bytes" }
      out["repr-digest"] = T::NET.sha("sha-256", body) unless PLAN["nodigest"]
      range = headers["range"].to_s.match(/\Abytes=(\d+)-(\d*)\z/)
      if_range = headers["if-range"]
      honour = !range.nil? && !PLAN["norange"] && (if_range.nil? || if_range == tag(PLAN["version"]))
      part = body
      if honour || (PLAN["lie"] && !range.nil?)
        start = range[1].to_i
        stop = (range[2].empty? ? SIZE - 1 : range[2].to_i) - PLAN["shortRange"]
        part = body.byteslice(start, stop - start + 1)
        status = 206
        star = !PLAN["starShort"].nil?
        out["content-range"] = "bytes #{start}-#{stop}/#{star ? '*' : SIZE}"
        if star
          part = part.byteslice(0, part.bytesize - PLAN["starShort"])
          PLAN["starShort"] = nil
        end
      end
      # A body of no declared length is one chunk, so that a cut in it
      # still reads as a cut.
      chunked = star || (PLAN["unsized"] && status == 200)
      cut = PLAN["cuts"].shift
    end
    if chunked
      out["transfer-encoding"] = "chunked"
    else
      out["content-length"] = part.bytesize
    end
    sock.write("HTTP/1.1 #{status} #{status == 206 ? 'Partial Content' : 'OK'}\r\n" +
      out.map { |k, v| "#{k}: #{v}\r\n" }.join + "connection: close\r\n\r\n")
    sock.write(part.bytesize.to_s(16) + "\r\n") if chunked
    sock.write(cut.nil? ? part : part.byteslice(0, cut))
    sock.write("\r\n0\r\n\r\n") if chunked && cut.nil?
    sock.flush
    sleep 0.02 unless cut.nil?
  end

  ACCEPTOR = Thread.new do
    loop do
      sock = SERVER.accept
      Thread.new(sock) do |s|
        serve(s)
      rescue StandardError
        nil
      ensure
        s.close rescue nil
      end
    end
  rescue IOError, SystemCallError
    nil
  end

  Minitest.after_run do
    if T.nothing?
      nil
    elsif READ.nil?
      T.lacking("resume", T::READ)
    else
      puts "binary: resume ran #{@@ran} case(s), #{@@failed} failed"
    end
    SERVER.close rescue nil
    ACCEPTOR.kill
  end

  def self.client(opts = {})
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => BASE, "auth" => { "active" => false }, "feature" => { "binary" => { "active" => true }.merge(opts) } }))
  end

  def self.handle(sdk)
    T.handle(sdk, READ)[1]
  end

  def self.partials(dir)
    Dir.children(dir).select { |n| n.end_with?(".part") }
  end

  def self.refused(&block)
    T.refused(&block)
  end

  CASES = []

  def self.add(name, &run)
    CASES << [name, run]
  end

  if !READ.nil? && T.has?("fs") && T.has?("resume")
    add("a cut body is asked again from where it stopped, If-Range on its validator") do |t|
      PLAN["cuts"] = [1000]
      file = File.join(T.tmpdir, "r.bin")
      seen = []
      handle(client).save(file, nil, { "progress" => ->(p) { seen << p } })
      t.assert_equal version(1), File.binread(file)
      t.assert_equal 2, GETS.length
      t.assert_equal "bytes=1000-#{SIZE - 1}", GETS[1]["range"]
      t.assert_equal '"r1"', GETS[1]["if-range"]
      t.assert_equal [SIZE, 2, false], seen.last.values_at("count", "attempt", "restarted")
      t.assert_equal [], partials(File.dirname(file))
    end

    add("three cuts at different offsets still make one whole file") do |t|
      PLAN["cuts"] = [500, 20000, 9000]
      file = File.join(T.tmpdir, "r.bin")
      handle(client).save(file)
      t.assert_equal version(1), File.binread(file)
      t.assert_equal 4, GETS.length
      t.assert_equal ["bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"], GETS[1..].map { |g| g["range"] }
    end

    add("a server that ignores the range restarts the file from zero, and says so") do |t|
      PLAN["cuts"] = [4000]
      PLAN["norange"] = true
      file = File.join(T.tmpdir, "r.bin")
      seen = []
      handle(client).save(file, nil, { "progress" => ->(p) { seen << p } })
      t.assert_equal version(1), File.binread(file)
      t.assert_equal true, seen.last["restarted"]
    end

    add("a file that changes between attempts is never joined: it restarts whole") do |t|
      PLAN["cuts"] = [30000]
      PLAN["retagAfter"] = 1
      file = File.join(T.tmpdir, "r.bin")
      handle(client).save(file)
      t.assert_equal version(2), File.binread(file)
      t.assert_equal '"r1"', GETS[1]["if-range"]
    end

    add("with restart: false a changed file fails binary_changed, and leaves nothing") do |t|
      PLAN["cuts"] = [30000]
      PLAN["retagAfter"] = 1
      dir = T.tmpdir
      t.assert_equal "binary_changed", refused { handle(client("restart" => false)).save(File.join(dir, "r.bin")) }.code
      t.assert_equal [], Dir.children(dir)
    end

    add("a server that answers a resume with another version is refused") do |t|
      PLAN["cuts"] = [30000]
      PLAN["retagAfter"] = 1
      PLAN["lie"] = true
      dir = T.tmpdir
      t.assert_equal "binary_truncated", refused { handle(client).save(File.join(dir, "r.bin")) }.code
      t.assert_equal [], Dir.children(dir)
    end

    add("a cut body of no declared length takes its length from the resume") do |t|
      PLAN["cuts"] = [1000]
      PLAN["unsized"] = true
      file = File.join(T.tmpdir, "r.bin")
      seen = []
      handle(client).save(file, nil, { "progress" => ->(p) { seen << p } })
      t.assert_equal version(1), File.binread(file)
      t.assert_equal "bytes=1000-", GETS[1]["range"]
      t.assert_equal SIZE, seen.last["total"]
    end

    add("a resume of no declared length that stops short of the file is refused") do |t|
      PLAN["cuts"] = [1000]
      PLAN["unsized"] = true
      PLAN["shortRange"] = 100
      PLAN["nodigest"] = true
      dir = T.tmpdir
      t.assert_equal "binary_truncated", refused { handle(client).save(File.join(dir, "r.bin")) }.code
      t.assert_equal [], Dir.children(dir)
    end

    add("a resume of unknown total is held to its own range, and asked again") do |t|
      PLAN["cuts"] = [1000]
      PLAN["unsized"] = true
      PLAN["starShort"] = 2000
      PLAN["nodigest"] = true
      file = File.join(T.tmpdir, "r.bin")
      handle(client).save(file)
      t.assert_equal version(1), File.binread(file)
      t.assert_equal ["bytes=1000-", "bytes=#{SIZE - 2000}-#{SIZE - 1}"], GETS[1..].map { |g| g["range"] }
    end

    add("a weak validator means no resume: one request, and the failure is final") do |t|
      PLAN["cuts"] = [1000]
      PLAN["weak"] = true
      dir = T.tmpdir
      h = handle(client)
      refused { h.save(File.join(dir, "r.bin"), { "keepPartial" => true }) }
      t.assert_equal 1, GETS.length
      t.assert_equal [], Dir.children(dir)
      t.assert_nil h.token
    end

    add("the attempts option bounds the loop") do |t|
      PLAN["cuts"] = [100, 100, 100, 100]
      dir = T.tmpdir
      refused { handle(client("attempts" => 3)).save(File.join(dir, "r.bin")) }
      t.assert_equal 3, GETS.length
      t.assert_equal [], Dir.children(dir)
    end

    if T.has?("digest")
      add("the digest is verified over the whole resumed file") do |t|
        PLAN["cuts"] = [33333]
        h = handle(client)
        h.save(File.join(T.tmpdir, "r.bin"))
        t.assert_equal({ "algorithm" => "sha-256", "verified" => true }, h.info["digest"])
      end
    end

    add("a kept partial resumes in another client from its token") do |t|
      PLAN["cuts"] = [5000]
      dir = T.tmpdir
      file = File.join(dir, "r.bin")
      first = handle(client("attempts" => 1))
      refused { first.save(file, { "keepPartial" => true }) }
      token = first.token
      t.assert_equal [5000, SIZE, '"r1"'], token.values_at("offset", "size", "etag")
      t.refute_includes JSON.generate(token), dir, "the token names a path"
      t.assert_equal 1, partials(dir).length

      other = handle(client)
      [token.merge("slot" => "other"), token.merge("offset" => 4000), token.merge("etag" => 'W/"r1"'),
        token.merge("part" => "../x.part")].each do |bad|
        t.assert_equal "binary_resume_invalid", refused { other.save(file, { "resume" => bad }) }.code, bad.inspect
      end
      t.assert_equal 1, GETS.length
      other.save(file, { "resume" => token })
      t.assert_equal version(1), File.binread(file)
      t.assert_equal "bytes=5000-69999", GETS[1]["range"]
      t.assert_equal '"r1"', GETS[1]["if-range"]
      t.assert_equal [], partials(dir)
    end

    if T.has?("stream")
      add("stream() is not resumed: a cut stream fails once") do |t|
        PLAN["cuts"] = [1000]
        reader = handle(client).stream
        refused { reader.each { |_c| nil } }
        t.assert_equal 1, GETS.length
      end
    end
  elsif !READ.nil? && T.has?("fs")
    add("without the resume plugin a cut save fails once, and a token is refused") do |t|
      PLAN["cuts"] = [1000]
      dir = T.tmpdir
      h = handle(client)
      refused { h.save(File.join(dir, "r.bin"), { "keepPartial" => true }) }
      t.assert_equal 1, GETS.length
      t.assert_equal [], Dir.children(dir)
      err = refused { h.save(File.join(dir, "r.bin"), { "resume" => { "binary$" => "resume" } }) }
      t.assert_equal "binary_feature_inactive", err.code
      t.assert_includes err.message, "resume plugin"
    end
  end

  # The same loop against the store and its simulated faults: no socket.
  if !READ.nil? && T.has?("fs") && T.has?("resume")
    SEED = version(3)

    def self.offline(net, opts = {})
      ProjectNameSDK.test({
        "entity" => { READ["entity"] => { "p1" => T.params(READ["point"]) } },
        "binary" => { READ["entity"] => { "p1" => { (READ["slot"].empty? ? "$body" : READ["slot"]) =>
          { "data" => SEED.bytes, "type" => MEDIA } } } },
        "net" => net,
      }, ProjectNameTestRunner.at_path({ "feature" => { "binary" => { "active" => true }.merge(opts) } }))
    end

    add("offline: a cut in the store's answer is resumed to the whole file") do |t|
      h = handle(offline({ "body" => { "cut" => { "after" => 12345, "times" => 2 } } }))
      file = File.join(T.tmpdir, "r.bin")
      h.save(file)
      t.assert_equal SEED, File.binread(file)
      t.assert_equal true, h.info.dig("digest", "verified") if T.has?("digest")
    end

    if T.has?("digest")
      add("offline: a corrupt byte fails the digest, and nothing is kept") do |t|
        h = handle(offline({ "body" => { "corrupt" => { "at" => 777 } } }))
        dir = T.tmpdir
        t.assert_equal "binary_digest_mismatch",
          refused { h.save(File.join(dir, "r.bin"), { "keepPartial" => true }) }.code
        t.assert_equal [], Dir.children(dir)
      end
    end

    add("offline: a stall shorter than the idle limit is waited through") do |t|
      slept = []
      h = handle(offline({ "sleep" => ->(ms) { slept << ms }, "body" => { "stall" => { "after" => 100, "ms" => 5 } } }))
      file = File.join(T.tmpdir, "r.bin")
      h.save(file)
      t.assert_equal SEED, File.binread(file)
      t.assert_equal [5], slept
    end
  end

  def test_this_sdk_has_a_save_to_resume_or_says_why_not
    skip "this SDK declares no binary slot" if T::NOSLOT
    assert(!CASES.empty? || READ.nil? || !T.has?("fs"), "no resume case was built")
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_resume_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      @@ran += 1
      self.class.reset
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# What a server, the path or the caller's own code may do to a transfer, and
# what the SDK holds against each, mostly on a scripted system.fetch.
class ProjectNameBinaryHardeningTest < Minitest::Test
  T = ProjectNameBinaryTest
  FILE = ("FILE-" + "x" * 995).b
  REASONS = { 200 => "OK", 204 => "No Content", 206 => "Partial Content", 300 => "Multiple Choices",
    301 => "Moved Permanently", 302 => "Found", 303 => "See Other", 304 => "Not Modified",
    307 => "Temporary Redirect", 308 => "Permanent Redirect", 413 => "Content Too Large",
    500 => "Internal Server Error" }.freeze

  @@ran = 0
  @@failed = 0

  Minitest.after_run do
    if T.nothing?
      nil
    elsif T::NOSLOT
      T.lacking("hardening", T::ANY)
    else
      puts "binary: hardening ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  # A body that counts what its consumer has pulled from it, and its close.
  class Counted
    attr_reader :pulls, :cancelled

    def initialize(chunks, size)
      @chunks = chunks
      @size = size
      @pulls = 0
      @cancelled = false
    end

    def each
      return enum_for(:each) unless block_given?
      loop do
        @pulls += 1
        break if @chunks < @pulls
        yield ([@pulls & 255].pack("C") * @size)
      end
    end

    def close
      @cancelled = true
    end
  end

  # A body that gives its pieces in turn and counts each time it is let go.
  # A piece that is an exception is raised; a Proc is called.
  class Let
    attr_reader :released

    def initialize(*pieces)
      @pieces = pieces
      @released = 0
    end

    def each
      return enum_for(:each) unless block_given?
      until @pieces.empty?
        piece = @pieces.shift
        piece = piece.call if piece.is_a?(Proc)
        raise piece if piece.is_a?(Exception)
        yield piece
      end
    end

    def close
      @released += 1
    end
  end

  # A system.fetch that answers each request from a script, and counts them.
  # A body it is sent is read whole first, as a transport would.
  def self.scripted(&reply)
    calls = []
    fetch = lambda do |url, fetchdef|
      calls << { "url" => url, "def" => fetchdef }
      begin
        body = fetchdef["body"]
        body.read if !body.nil? && !body.is_a?(String) && body.respond_to?(:read)
        [reply.call(url, fetchdef, calls.length), nil]
      rescue StandardError => e
        [nil, e]
      end
    end
    [calls, fetch]
  end

  def self.answer(status, headers = {}, body = nil)
    res = { "status" => status, "statusText" => REASONS[status] || "X", "headers" => headers }
    return res if [204, 304].include?(status) || body.nil?
    if body.is_a?(String)
      res["body"] = body
      if ProjectNameUtilities.header_value(headers, "content-type").include?("json")
        res["json"] = -> { JSON.parse(body) }
      end
    else
      res["stream"] = body
    end
    res
  end

  def self.json(text)
    answer(200, { "content-type" => "application/json" }, text)
  end

  def self.via(fetch, opts = {}, sdkopts = {}, features = {})
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://api.test", "auth" => { "active" => false } }.merge(sdkopts)
      .merge("system" => { "fetch" => fetch }, "feature" => { "binary" => { "active" => true }.merge(opts) }.merge(features))))
  end

  # A project may start retry for every client, which asks again after an error.
  ONCE = { "retry" => { "active" => false } }.freeze

  def self.partials(dir)
    Dir.children(dir).select { |n| n.end_with?(".part") }
  end

  def self.encode(text)
    text.b.bytes.map { |b| format("%%%02X", b) }.join
  end

  def self.add(name, &run)
    CASES << [name, run]
  end

  CASES = []
  FOUND = T::FOUND
  READ = FOUND["read"].first
  WRITE = FOUND["write"].find { |w| FOUND["read"].any? { |r| r["entity"] == w["entity"] && r["slot"] == w["slot"] } } ||
    FOUND["write"].first
  MULTI = FOUND["multipart"].first
  MEDIA = (READ.nil? ? nil : READ.dig("point", "response", "media")) || "application/octet-stream"

  def self.typed(extra = {})
    { "content-type" => MEDIA }.merge(extra)
  end

  def self.handle(sdk, slot)
    T.handle(sdk, slot)[1]
  end

  def self.refused(&block)
    T.refused(&block)
  end

  unless READ.nil?
    add("H1: a 204, a 300 and a redirect past the hop limit are their status errors") do |t|
      [[204, nil], [300, "CHOICES"]].each do |status, body|
        _, fetch = scripted { answer(status, typed, body) }
        err = refused { handle(via(fetch), READ).bytes }
        t.assert_equal "request_status", err.code, status.to_s
        t.assert_equal status, err.status
      end
      calls, fetch = scripted { |url| answer(302, typed("location" => url), "NOT-THE-FILE") }
      err = refused { handle(via(fetch), READ).bytes }
      t.assert_equal "request_status", err.code
      t.assert_equal 302, err.status
      t.assert_equal 6, calls.length
    end

    add("H2: a Content-Range other than the range asked, or unparsable, is refused") do |t|
      [[{ "last" => 10 }, "bytes 0-9/*"], [{ "start" => 0, "length" => 10 }, "bytes 0-9/5"],
        [{ "start" => 5, "length" => 3 }, "bytes 7-5/*"],
        [{ "start" => 0, "length" => 10 }, "bytes 0-9/99999999999999999999"],
        [{ "start" => 0, "length" => 10 }, "bytes +0-9/10"],
        [{ "start" => 0, "length" => 10 }, "bytes 0x0-9/10"]].each do |range, header|
        _, fetch = scripted { answer(206, typed("content-range" => header, "content-length" => "10"), FILE.byteslice(0, 10)) }
        t.assert_equal "binary_truncated", refused { handle(via(fetch), READ).bytes({ "range" => range }) }.code, header
      end
      _, fetch = scripted { answer(206, typed("content-range" => "bytes 0-9/1000", "content-length" => "10"), FILE.byteslice(0, 10)) }
      t.assert_equal FILE.byteslice(0, 10), handle(via(fetch), READ).bytes({ "range" => { "start" => 0, "length" => 10 } })
    end

    add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large") do |t|
      _, hex = scripted { answer(200, typed("content-length" => "0x10"), FILE) }
      t.assert_equal FILE.bytesize, handle(via(hex), READ).bytes.bytesize
      _, big = scripted { answer(200, typed("content-length" => "99999999999999999999"), FILE) }
      t.assert_equal "binary_too_large", refused { handle(via(big), READ).bytes }.code
      if T.has?("stream")
        _, big = scripted { answer(200, typed("content-length" => "99999999999999999999"), FILE) }
        t.assert_equal "binary_too_large", refused { handle(via(big), READ).stream.each { |_c| nil } }.code
      end
    end

    add("H4: a body that ends before its declared length is binary_truncated, its cause unseen") do |t|
      _, fetch = scripted do
        answer(200, typed("content-length" => "10"), Enumerator.new do |y|
          y << ("\0" * 5).b
          raise TypeError, "terminated at /local/x"
        end)
      end
      err = refused { handle(via(fetch), READ).bytes }
      t.assert_equal "binary_truncated", err.code
      t.refute err.to_h.key?("cause"), "the cause is serialised"
      t.refute_includes err.to_json + err.message, "/local/x"
    end

    add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid") do |t|
      if T.has?("stream")
        [-1, Float::NAN, Float::INFINITY, 1.5].each do |bad|
          _, fetch = scripted { answer(200, typed, FILE) }
          n = 0
          handle(via(fetch, { "size" => { "max" => bad } }), READ).stream.each { |chunk| n += chunk.bytesize }
          t.assert_equal FILE.bytesize, n, "size.max #{bad}"
        end
      end
      calls, fetch = scripted { answer(200, typed, FILE) }
      t.assert_equal "binary_range_invalid", refused {
        handle(via(fetch), READ).bytes({ "range" => { "start" => 9007199254740991, "length" => 2 } })
      }.code
      t.assert_equal 0, calls.length
    end

    add("H6: a digest that does not parse fails closed; of two, the last counts") do |t|
      _, bad = scripted { answer(200, typed("repr-digest" => "sha-256=:not base64!:"), FILE) }
      t.assert_equal "binary_digest_mismatch", refused { handle(via(bad), READ).bytes }.code
      _, twice = scripted do
        answer(200, typed("repr-digest" => T::NET.sha("sha-256", "x") + ", " + T::NET.sha("sha-256", FILE)), FILE)
      end
      h = handle(via(twice), READ)
      t.assert_equal FILE, h.bytes
      t.assert_equal T.has?("digest"), h.info.dig("digest", "verified")
    end

    add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled") do |t|
      body = Counted.new(1024, 1024)
      _, fetch = scripted { answer(500, { "content-type" => "application/json" }, body) }
      err = refused { handle(via(fetch), READ).bytes }
      t.assert_equal 500, err.status
      t.assert body.pulls <= 64 + 3, "pulled #{body.pulls} chunks of the error body"
      t.assert body.cancelled, "the rest of the error body was not let go"
    end

    add("H13: the explain record never holds the transfer record") do |t|
      canary = ("H13-CANARY-" + "z" * 40).b
      _, fetch = scripted { answer(200, typed, canary) }
      explain = {}
      handle(via(fetch), READ).bytes(nil, { "explain" => explain })
      t.refute_nil explain["fetchdef"], "no explain record"
      t.refute explain["fetchdef"].key?("transfer") || explain["fetchdef"].key?("reopen"), "the transfer is shown"
      t.refute_includes explain.inspect, canary
    end

    add("H16: a refused or abandoned download releases its body") do |t|
      wrong = Counted.new(10, 100)
      _, fetch = scripted { answer(200, { "content-type" => "text/html" }, wrong) }
      t.assert_equal "binary_type_unexpected", refused { handle(via(fetch), READ).bytes }.code
      t.assert wrong.cancelled, "the refused body was not let go"
      if T.has?("stream")
        left = Counted.new(10, 100)
        _, fetch = scripted { answer(200, typed, left) }
        handle(via(fetch), READ).stream.each { break }
        t.assert left.cancelled, "an abandoned stream() did not let its body go"
      end
    end

    add("H17: the feature knows its records weakly, and the slot's record lives on its entity") do |t|
      _, fetch = scripted { answer(200, typed, FILE) }
      sdk = via(fetch)
      ent, h = T.handle(sdk, READ)
      h.bytes
      feature = sdk._binary
      t.assert_kind_of ObjectSpace::WeakMap, feature.instance_variable_get(:@mine)
      t.assert_equal 200, (ent.instance_variable_get(:@_binary_info) || {}).dig(READ["slot"], "status")
      held = feature.instance_variables.map { |v| feature.instance_variable_get(v) }
        .select { |v| v.is_a?(Hash) || v.is_a?(Array) }
      t.assert held.none? { |v| (v.is_a?(Hash) ? v.keys + v.values : v).any? { |x| x.equal?(ent) } },
        "the feature holds the entity"
    end

    if T.has?("stream")
      add("H42: a stream() that was never read is let go by cancel()") do |t|
        [1, 2].each do |times|
          body = Counted.new(64, 1024)
          _, fetch = scripted { answer(200, typed, body) }
          reader = handle(via(fetch), READ).stream
          times.times { reader.cancel }
          t.assert body.cancelled, "#{times}: the response of an unread stream was kept open"
          t.assert_equal 0, body.pulls
        end
      end

      add("H19: a slow reader holds the download back") do |t|
        body = Counted.new(64, 1024)
        _, fetch = scripted { answer(200, typed, body) }
        taken = 0
        handle(via(fetch), READ).stream.each do |_chunk|
          taken += 1
          break if 3 <= taken
        end
        t.assert body.pulls <= taken + 3, "pulled #{body.pulls} for #{taken} read"
      end
    end

    add("H20: a supplied fetch is asked not to follow, and its own redirect is refused") do |t|
      calls, hop = scripted { answer(302, typed("location" => "http://elsewhere.test/f"), "") }
      t.assert_equal "binary_redirect_refused", refused { handle(via(hop), READ).bytes }.code
      t.assert_equal "manual", calls[0]["def"]["redirect"]
      _, followed = scripted do
        answer(200, typed, FILE).merge("redirected" => true, "url" => "http://elsewhere.test/f")
      end
      t.assert_equal "binary_redirect_refused", refused { handle(via(followed), READ).bytes }.code
      _, moved = scripted { answer(200, typed, FILE).merge("url" => "http://elsewhere.test/f") }
      t.assert_equal "binary_redirect_refused", refused { handle(via(moved), READ).bytes }.code
    end

    add("a file that is not ready is asked for again by the same request, and no cache keeps that answer") do |t|
      cached = defined?(ProjectNameCacheFeature) ? { "cache" => { "active" => true } } : {}
      [{}, cached].each do |features|
        calls, fetch = scripted do |_url, _def, n|
          n > 2 ? answer(200, typed, FILE) : answer(202, { "content-type" => "application/json", "retry-after" => "0" }, "{}")
        end
        t.assert_equal FILE, handle(via(fetch, {}, {}, features), READ).bytes
        t.assert_equal [3, 1], [calls.length, calls.map { |c| [c["url"], *c["def"].values_at("method", "headers")] }.uniq.length]
      end
    end

    add("a wait is a count of seconds or an HTTP date, and nothing else") do |t|
      now = Time.utc(2026, 1, 2, 3, 4, 5).to_i * 1000
      date = ->(rest) { "Fri, #{rest} GMT" }
      { "7" => 7000, " 7\t" => 7000, "0" => 0, date.call("02 Jan 2026 03:04:12") => 7000,
        date.call("02 Jan 2026 03:04:60") => 55_000, date.call("02 Jan 2026 03:04:04") => 0,
        date.call("01 Jan 2027 03:04:05") => 364 * 86_400_000 }.each do |text, wait|
        t.assert_equal wait, ProjectNameUtilities.retry_after_ms(text, now), text
      end
      ["", "-5", "1e3", "soon", *["00 Jan 2026 03:04:12", "32 Jan 2026 03:04:12", "02 Foo 2026 03:04:12",
        "02 Jan 2026 24:04:12", "02 Jan 2026 03:60:12", "02 Jan 2026 03:04:61"].map(&date)].each do |text|
        t.assert_nil ProjectNameUtilities.retry_after_ms(text, now), text
      end
    end

    add("a file asked for by another method than GET is not asked for again") do |t|
      point = READ["point"]
      method = point["method"]
      point["method"] = "POST"
      calls, fetch = scripted { answer(202, { "retry-after" => "0" }) }
      err = refused { handle(via(fetch), READ).bytes }
      t.assert_equal ["request_status", 202, ["POST"]], [err.code, err.status, calls.map { |c| c["def"]["method"] }]
    ensure
      point["method"] = method
    end

    add("H22: a progress callback that raises never changes a read") do |t|
      progress = ->(_p) { raise "CALLER-CALLBACK" }
      calls, fetch = scripted { answer(200, typed, FILE) }
      t.assert_equal FILE, handle(via(fetch), READ).bytes(nil, { "progress" => progress })
      t.assert_equal 1, calls.length
      if T.has?("stream")
        _, fetch = scripted { answer(200, typed, FILE) }
        got = "".b
        handle(via(fetch), READ).stream(nil, { "progress" => progress }).each { |chunk| got << chunk }
        t.assert_equal FILE, got
      end
    end

    add("H29: a coded answer is never digest-verified; identity listed twice is identity") do |t|
      io = StringIO.new("".b)
      gz = Zlib::GzipWriter.new(io)
      gz.write(FILE)
      gz.close
      coded = io.string
      digests = { "content-digest" => T::NET.sha("sha-256", coded), "repr-digest" => T::NET.sha("sha-256", coded) }
      _, fetch = scripted { answer(200, typed({ "content-encoding" => "gzip" }.merge(digests)), FILE) }
      h = handle(via(fetch, { "identity" => false }), READ)
      t.assert_equal FILE, h.bytes
      t.assert_equal({ "algorithm" => "sha-256", "verified" => false, "reason" => "coded" }, h.info["digest"])
      _, fetch = scripted { answer(200, typed({ "content-encoding" => "gzip" }.merge(digests)), FILE) }
      t.assert_equal "binary_digest_required",
        refused { handle(via(fetch, { "identity" => false, "digest" => { "required" => true } }), READ).bytes }.code
      ["identity, identity", " IDENTITY ,identity"].each do |listed|
        _, fetch = scripted { answer(200, typed("content-encoding" => listed, "repr-digest" => T::NET.sha("sha-256", FILE)), FILE) }
        one = handle(via(fetch), READ)
        t.assert_equal FILE, one.bytes, listed
        t.assert_equal T.has?("digest"), one.info.dig("digest", "verified"), listed
      end
    end

    add("A11: a slot outside the entity's is unknown to info(), and a digest name is only a name") do |t|
      _, fetch = scripted do
        answer(200, typed("repr-digest" => "__proto__=:AAAA:, constructor=x, " + T::NET.sha("sha-256", FILE)), FILE)
      end
      h = handle(via(fetch), READ)
      h.bytes
      t.assert_equal T.has?("digest"), h.info.dig("digest", "verified")
      # Only an entity with named slots takes a slot name.
      named = FOUND["read"].find { |r| !r["slot"].empty? }
      unless named.nil?
        ent, = T.handle(via(fetch), named)
        ["toString", "__proto__", "constructor", "nope"].each do |name|
          err = refused { ent.binary(name).info }
          t.assert_equal "binary_slot_unknown", err.code, name
        end
      end
    end

    add("A11: an unread body is let go, whatever the answer") do |t|
      [304, 200].each do |status|
        body = Counted.new(10, 10)
        _, fetch = scripted do
          { "status" => status, "statusText" => "x",
            "headers" => { "content-type" => status == 304 ? MEDIA : "text/html" }, "stream" => body }
        end
        refused { handle(via(fetch), READ).bytes }
        t.assert body.cancelled, "the body of a #{status} was not let go"
      end
    end

    if T.has?("stream") && T.has?("digest")
      add("A6: a stream() that fails while it is read is the SDK's error, with its prefix") do |t|
        _, fetch = scripted { answer(200, typed("repr-digest" => T::NET.sha("sha-256", "other")), FILE) }
        reader = handle(via(fetch), READ).stream
        err = refused { reader.each { |_c| nil } }
        t.assert_equal "binary_digest_mismatch", err.code
        t.assert_match(/\A\w+SDK: \w+: The file does not match/, err.message)
      end
    end
  end

  if !READ.nil? && T.has?("fs")
    add("H1: a 304 to a conditional save leaves the file and creates nothing") do |t|
      dir = T.tmpdir
      file = File.join(dir, "keep.wav")
      File.write(file, "PRECIOUS-LOCAL-COPY")
      _, fetch = scripted { answer(304, typed("etag" => '"v1"')) }
      err = refused { handle(via(fetch), READ).save(file, { "overwrite" => true, "ifNoneMatch" => '"v1"' }) }
      t.assert_equal "request_status", err.code
      t.assert_equal 304, err.status
      t.assert_equal "PRECIOUS-LOCAL-COPY", File.read(file)
      t.assert_equal ["keep.wav"], Dir.children(dir)
    end

    add("H8 H9: a missing directory and a long name are refused before any request, naming no path") do |t|
      dir = T.tmpdir
      [[File.join(dir, "no-such-sub", "x.wav"), "no-such-sub"],
        [File.join(dir, "n" * 300 + ".wav"), "nnnnnnnnnn"]].each do |file, secret|
        calls, fetch = scripted { answer(200, typed, FILE) }
        explain = {}
        err = refused { handle(via(fetch), READ).save(file, nil, { "explain" => explain }) }
        t.assert_equal "binary_path_refused", err.code, err.message
        t.assert_equal 0, calls.length
        text = err.message + err.to_json + explain.inspect
        t.refute text.include?(dir) || text.include?(secret), text
      end
      file = File.join(dir, "plain-file")
      File.write(file, "x")
      _, fetch = scripted { answer(200, typed, FILE) }
      err = refused { handle(via(fetch), READ).save(File.join(file, "x.wav")) }
      t.assert_equal "binary_path_refused", err.code
      t.refute_includes err.message, dir
    end

    add("H9: a special file is never a destination, nor a source") do |t|
      dir = T.tmpdir
      fifo = File.join(dir, "pipe")
      made = begin
        File.mkfifo(fifo)
        true
      rescue NotImplementedError, SystemCallError
        T.say "binary: hardening: no FIFO on this platform; the destination half is not run"
        false
      end
      if made
        calls, fetch = scripted { answer(200, typed, FILE) }
        t.assert_equal "binary_path_refused", refused { handle(via(fetch), READ).save(fifo, { "overwrite" => true }) }.code
        t.assert_equal 0, calls.length
      end
      if File.exist?("/dev/zero")
        _, fetch = scripted { answer(200, typed, FILE) }
        t.assert_equal "binary_source_refused", refused { via(fetch).binary.path("/dev/zero") }.code
      end
    end

    add("H10: a server name of 250 bytes saves whole; of 300, cut at a character") do |t|
      ["a" * 246 + ".wav", "é" * 150 + ".wav"].each do |name|
        dir = T.tmpdir
        _, fetch = scripted { answer(200, typed("content-disposition" => "attachment; filename*=UTF-8''" + encode(name)), FILE) }
        handle(via(fetch), READ).save_into(dir)
        saved = Dir.children(dir).first.dup.force_encoding(Encoding::UTF_8)
        t.assert saved.bytesize <= 255, saved
        t.assert saved.valid_encoding?, "cut inside a character"
        t.assert name.start_with?(saved.sub(/\.wav\z/, "")) || saved == name, saved
        t.assert_equal [], partials(dir)
      end
    end

    add("H11: dotfiles, controls and bidi controls never reach a saved name") do |t|
      [["attachment; filename=\".bashrc\"", "bashrc"],
        ["attachment; filename*=UTF-8''" + encode("invoice‮txt.exe"), "invoicetxt.exe"],
        ["attachment; filename*=UTF-8''" + encode("a\u0085b c.wav"), "abc.wav"],
        ["attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"],
        ["attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%FF.wav", "plain.wav"],
        ["attachment; filename*=UTF-8''%E3%80%80", nil]].each do |header, want|
        dir = T.tmpdir
        _, fetch = scripted { answer(200, typed("content-disposition" => header), FILE) }
        h = handle(via(fetch), READ)
        if want.nil?
          t.assert_equal "binary_path_refused", refused { h.save_into(dir) }.code, header
        else
          h.save_into(dir)
          t.assert_equal [want], Dir.children(dir).map { |n| n.dup.force_encoding(Encoding::UTF_8) }, header
        end
      end
    end

    add("H12: a progress callback that raises is ignored; a body that breaks, or a non-local exit, leaves no partial") do |t|
      dir = T.tmpdir
      _, fetch = scripted { answer(200, typed, FILE) }
      handle(via(fetch), READ).save(File.join(dir, "p.wav"), nil, { "progress" => ->(_p) { raise "caller" } })
      t.assert_equal ["p.wav"], Dir.children(dir)
      broken = T.tmpdir
      _, fetch = scripted do
        answer(200, typed("content-length" => FILE.bytesize.to_s), Enumerator.new do |y|
          y << FILE.byteslice(0, 100)
          raise TypeError, "cut"
        end)
      end
      refused { handle(via(fetch), READ).save(File.join(broken, "p.wav")) }
      t.assert_equal [], Dir.children(broken)
      thrown = T.tmpdir
      _, fetch = scripted { answer(200, typed, Counted.new(4, 100)) }
      h = handle(via(fetch), READ)
      catch(:out) { h.save(File.join(thrown, "p.wav"), nil, { "progress" => ->(_p) { throw :out } }) }
      catch(:out) { h.pipe(->(_c) { throw :out }) } if T.has?("stream")
      t.assert_equal [], Dir.children(thrown)
    end

    add("H14: a cancel from another thread interrupts a stalled save, and leaves nothing") do |t|
      T::NET.reset
      T::NET.fault = "stall"
      dir = T.tmpdir
      cancelled = false
      h = handle(T.client, READ)
      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      err = refused do
        h.save(File.join(dir, "s.wav"), nil, { "signal" => -> { cancelled },
          "progress" => ->(_p) { Thread.new { sleep 0.05; cancelled = true } } })
      end
      t.assert_equal "request_aborted", err.code
      t.assert Process.clock_gettime(Process::CLOCK_MONOTONIC) - began < 10, "the stalled read was not interrupted"
      t.assert_equal [], Dir.children(dir)
      T::NET.reset
    end

    add("H22: a progress callback that raises never changes a save, nor makes it ask again") do |t|
      dir = T.tmpdir
      file = File.join(dir, "g.bin")
      calls, fetch = scripted { answer(200, typed("etag" => '"k1"'), FILE) }
      h = handle(via(fetch), READ)
      seen = []
      h.save(file, nil, { "progress" => ->(_p) { seen << h.info&.dig("status"); raise "CALLER-CALLBACK" } })
      t.assert_equal FILE, File.binread(file)
      t.assert_equal 1, calls.length
      t.assert_equal 200, h.info["status"]
      t.assert_equal 200, seen.last, "the final report came before the record"
      t.assert_equal ["g.bin"], Dir.children(dir)
    end

    add("H27: a name the server gives never replaces a file, whatever overwrite says") do |t|
      dir = T.tmpdir
      File.write(File.join(dir, "keep-me.cfg"), "LOCAL")
      _, fetch = scripted { answer(200, typed("content-disposition" => "attachment; filename=\"keep-me.cfg\""), FILE) }
      err = refused { handle(via(fetch), READ).save_into(dir, { "overwrite" => true, "name" => "mine.bin" }) }
      t.assert_equal "binary_exists", err.code
      t.assert err.message.include?("keep-me.cfg") && err.message.include?("server"), err.message
      t.refute_includes err.message, dir
      t.assert_equal "LOCAL", File.read(File.join(dir, "keep-me.cfg"))
      t.assert_equal ["keep-me.cfg"], Dir.children(dir)
      File.write(File.join(dir, "mine.bin"), "OLD")
      _, fetch = scripted { answer(200, typed, FILE) }
      handle(via(fetch), READ).save_into(dir, { "overwrite" => true, "name" => "mine.bin" })
      t.assert_equal FILE, File.binread(File.join(dir, "mine.bin"))
    end

    add("A11: format characters never reach a saved name; the header is read parameter by parameter") do |t|
      [["attachment; filename*=UTF-8''" + encode("invoice؜txt.exe"), "invoicetxt.exe"],
        ["attachment; filename*=UTF-8''" + encode("pay​pal.exe"), "paypal.exe"],
        ["attachment; filename*=UTF-8''" + encode("﻿report.pdf"), "report.pdf"],
        ["attachment; filename*=UTF-8''" + encode("​"), nil],
        ["attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"],
        ["attachment; xfilename=\"chosen.exe\"", nil],
        ["attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"]].each do |header, want|
        dir = T.tmpdir
        _, fetch = scripted { answer(200, typed("content-disposition" => header), FILE) }
        h = handle(via(fetch), READ)
        if want.nil?
          t.assert_equal "binary_path_refused", refused { h.save_into(dir) }.code, header
        else
          h.save_into(dir)
          t.assert_equal [want], Dir.children(dir).map { |n| n.dup.force_encoding(Encoding::UTF_8) }, header
        end
      end
    end
  end

  unless WRITE.nil?
    ok200 = -> { answer(200, { "content-type" => "application/json" }, "{}") }

    if T.has?("fs")
      add("H8: a path source removed after it was made fails naming no path") do |t|
        dir = T.tmpdir
        src = File.join(dir, "secret-source-name.wav")
        File.binwrite(src, FILE)
        _, fetch = scripted { ok200.call }
        sdk = via(fetch)
        source = sdk.binary.path(src)
        File.unlink(src)
        err = refused { handle(sdk, WRITE).put(source) }
        t.assert_equal "binary_source_refused", err.code, err.message
        text = err.message + err.to_json
        t.refute text.include?(dir) || text.include?("secret-source-name"), text
      end

      add("H37: a path source replaced by a FIFO or another file is refused, without blocking") do |t|
        dir = T.tmpdir
        src = File.join(dir, "src.bin")
        _, fetch = scripted { ok200.call }
        sdk = via(fetch)
        File.binwrite(src, FILE)
        same = sdk.binary.path(src)
        File.binwrite(src + ".new", "\x01".b * FILE.bytesize)
        File.rename(src + ".new", src)
        t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(same) }.code
        fifo = sdk.binary.path(src)
        File.unlink(src)
        made = begin
          File.mkfifo(src)
          true
        rescue NotImplementedError, SystemCallError
          T.say "binary: hardening: no FIFO on this platform; the FIFO half is not run"
          false
        end
        if made
          began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(fifo) }.code
          t.assert Process.clock_gettime(Process::CLOCK_MONOTONIC) - began < 5, "the open blocked"
        end
      end

      add("an empty file that has grown when it is sent again is refused") do |t|
        src = File.join(T.tmpdir, "grown.bin")
        File.binwrite(src, "")
        calls, fetch = scripted do
          File.binwrite(src, "late")
          answer(307, { "location" => "/moved" })
        end
        sdk = via(fetch)
        source = sdk.binary.path(src)
        t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(source) }.code
        t.assert_equal 1, calls.length
      end
    end

    if T.has?("stream")
      add("a stream source declaring more bytes than it yields, or fewer, is refused") do |t|
        [10, 3].each do |size|
          _, fetch = scripted { ok200.call }
          sdk = via(fetch)
          source = sdk.binary.stream([("\0" * 5).b], { "size" => size })
          t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(source) }.code, "size #{size}"
        end
      end

      add("a stream that declares no bytes and gives some sends nothing") do |t|
        calls = 0
        sdk = via(lambda do |_url, _fetchdef|
          calls += 1
          [ok200.call, nil]
        end)
        source = sdk.binary.stream(["abc".b], { "size" => 0 })
        t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(source) }.code
        t.assert_equal 0, calls
      end

      add("a source that fills one buffer again for each piece has every piece sent as it was given") do |t|
        [{ "size" => 3000 }, {}].each do |opts|
          got = "".b
          sdk = via(lambda do |_url, fetchdef|
            got << fetchdef["body"].read
            [ok200.call, nil]
          end)
          refill = Enumerator.new do |out|
            piece = "".b
            [1, 2, 3, 0].each do |n|
              piece.replace(n.chr.b * 1000)
              out << piece unless n.zero?
            end
          end
          handle(sdk, WRITE).put(sdk.binary.stream(refill, opts))
          t.assert_equal [1, 2, 3].map { |n| n.chr.b * 1000 }.join, got, opts.to_s
        end
      end

      add("a stream longer than it declares gives no request the whole of that length") do |t|
        got = 0
        sdk = via(lambda do |_url, fetchdef|
          while (piece = fetchdef["body"].read(3)) && !piece.empty?
            got += piece.bytesize
          end
          [ok200.call, nil]
        rescue StandardError => e
          [nil, e]
        end)
        source = sdk.binary.stream(["abc".b, "de".b], { "size" => 3 })
        t.assert_equal "binary_source_refused", refused { handle(sdk, WRITE).put(source) }.code
        t.assert_operator got, :<, 3, "bytes that went"
      end

      add("H15: an upload answered early releases its stream source") do |t|
        closed = false
        caller_stream = Object.new
        caller_stream.define_singleton_method(:read) { |n = nil, _buf = nil| ("\0" * (n || 1024)).b }
        caller_stream.define_singleton_method(:close) { closed = true }
        calls = []
        fetch = lambda do |url, fetchdef|
          calls << url
          [answer(413, { "content-type" => "application/json" }, "{}"), nil]
        end
        sdk = via(fetch)
        t.assert_equal 413, refused { handle(sdk, WRITE).put(sdk.binary.stream(caller_stream)) }.status
        t.assert closed, "the caller's stream was not closed"
      end

      add("a Pathname as a stream source sends its file once, and lets it go") do |t|
        whole = File.binread(__FILE__)
        [nil, 10].each do |most|
          files = []
          path = Pathname.new(__FILE__)
          path.define_singleton_method(:open) { |*args| super(*args).tap { |file| files << file } }
          got = nil
          sdk = via(lambda do |_url, fetchdef|
            got = fetchdef["body"].read(most)
            [answer(most.nil? ? 200 : 413, { "content-type" => "application/json" }, "{}"), nil]
          end)
          put = -> { handle(sdk, WRITE).put(sdk.binary.stream(path, { "size" => whole.bytesize })) }
          most.nil? ? put.call : refused(&put)
          t.assert_equal whole.byteslice(0, most || whole.bytesize), got
          t.assert_equal [true], files.map(&:closed?)
        end
      end

      add("H19: a slow transport holds the upload back") do |t|
        produced = 0
        seen = -1
        fetch = lambda do |_url, fetchdef|
          fetchdef["body"].read(1024)
          fetchdef["body"].read(1024)
          seen = produced
          [answer(413, { "content-type" => "application/json" }, "{}"), nil]
        end
        sdk = via(fetch)
        source = sdk.binary.stream(Enumerator.new { |y| loop { produced += 1; y << ("\0" * 1024).b } })
        refused { handle(sdk, WRITE).put(source) }
        t.assert 0 <= seen && seen <= 2 + 3, "produced #{seen} chunks for 2 read"
      end
    end

    add("an upload that is answered 202 is done, whatever the answer says to ask") do |t|
      calls, fetch = scripted { answer(202, { "content-type" => "application/json", "retry-after" => "0" }, "{}") }
      ent, h = T.handle(via(fetch), WRITE)
      t.assert_same ent, h.put(FILE)
      t.assert_equal [1, 202], [calls.length, h.info["status"]]
    end

    add("H22 B10: a progress callback that raises never changes a put; info() has the bytes sent") do |t|
      progress = ->(_p) { raise "CALLER-CALLBACK" }
      _, fetch = scripted { ok200.call }
      sdk = via(fetch)
      ent, h = T.handle(sdk, WRITE)
      h.put(("\0" * 300).b, nil, { "progress" => progress })
      t.assert_equal 300, h.info["size"]
      if T.has?("stream")
        T.arm(ent, WRITE)
        h.put(sdk.binary.stream([("\0" * 400).b], { "size" => 400 }), nil, { "progress" => progress })
        t.assert_equal 400, h.info["size"]
      end
    end
  end

  unless MULTI.nil?
    add("H21: a multipart create answered 302 is refused; a 303 is followed") do |t|
      field = MULTI["point"]["body"]["fields"].find { |f| f["binary"] == true }
      [302, 301].each do |status|
        _, fetch = scripted do |_u, fdef|
          fdef["method"] == "POST" ? answer(status, { "location" => "/elsewhere" }, "") : json('{"id":"p1"}')
        end
        sdk = via(fetch)
        err = refused do
          sdk.public_send(MULTI["accessor"]).public_send(MULTI["op"],
            T.call_args(MULTI["point"], field["name"] => sdk.binary.bytes(FILE)))
        end
        t.assert_equal "binary_redirect_refused", err.code, status.to_s
      end
      calls, fetch = scripted do |_u, fdef|
        fdef["method"] == "POST" ? answer(303, { "location" => "/done" }, "") : json('{"id":"p1"}')
      end
      sdk = via(fetch)
      sdk.public_send(MULTI["accessor"]).public_send(MULTI["op"],
        T.call_args(MULTI["point"], field["name"] => sdk.binary.bytes(FILE)))
      t.assert_equal ["POST", "GET"], calls.map { |c| c["def"]["method"] }
    end
  end

  if !READ.nil? && T.has?("stream") && defined?(ProjectNameMetricsFeature) && defined?(ProjectNameAuditFeature)
    add("A6: a stream() is recorded as handed over, with no byte count") do |t|
      _, fetch = scripted { answer(200, typed("content-length" => FILE.bytesize.to_s), FILE) }
      sdk = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://api.test", "auth" => { "active" => false }, "system" => { "fetch" => fetch },
        "feature" => { "binary" => { "active" => true }, "metrics" => { "active" => true }, "audit" => { "active" => true } } }))
      h = handle(sdk, READ)
      size = 0
      h.stream.each { |chunk| size += chunk.bytesize }
      t.assert_equal FILE.bytesize, size
      records = sdk.instance_variable_get(:@_audit)["records"]
      metrics = sdk.instance_variable_get(:@_metrics)
      t.assert_nil metrics["total"]["bytes"]
      t.assert_equal true, records.last["streamed"]
      t.refute records.last.key?("bytes")
      t.assert_equal FILE, h.bytes
      t.assert_equal({ "read" => FILE.bytesize, "written" => 0 }, metrics["total"]["bytes"])
      t.refute metrics["total"].key?("via"), "no link moved it"
      t.assert_equal FILE.bytesize, records.last["bytes"]
      t.refute records.last.key?("streamed")
    end
  end

  if !READ.nil? && T.has?("fs") && T.has?("resume")
    RSIZE = 20000
    FULL = (0...RSIZE).map { |i| (i * 11 + 17) & 255 }.pack("C*")

    # A body that sends its bytes and then breaks, as a dropped connection does.
    def self.broken(bytes)
      body = Enumerator.new do |out|
        out << bytes
        raise IOError, "connection reset"
      end
      body.define_singleton_method(:close) { nil }
      body
    end

    def self.cut(at, headers = {})
      answer(200, typed({ "etag" => '"k1"', "content-length" => RSIZE.to_s }.merge(headers)),
        broken(FULL.byteslice(0, at)))
    end

    # A 206 for the rest of the file from `first`, each header overridable,
    # or left out when given as nil.
    def self.rest(first, over = {}, body = nil)
      headers = typed({ "etag" => '"k1"', "content-range" => "bytes #{first}-#{RSIZE - 1}/#{RSIZE}",
        "content-length" => (RSIZE - first).to_s })
      over.each { |k, v| v.nil? ? headers.delete(k) : headers[k] = v }
      answer(206, headers, body || FULL.byteslice(first..))
    end

    # A save broken at `at` bytes that kept its partial.
    def self.kept(at = 5000)
      dir = T.tmpdir
      file = File.join(dir, "k.bin")
      _, fetch = scripted { cut(at) }
      h = handle(via(fetch, { "attempts" => 1 }), READ)
      err = refused { h.save(file, { "keepPartial" => true }) }
      token = h.token
      part = File.join(dir, token.nil? ? "none" : token["part"].to_s)
      { "dir" => dir, "file" => file, "err" => err, "token" => token, "part" => part, "h" => h,
        "bytes" => -> { File.binread(part) } }
    end

    add("H22: a progress callback that raises is not a broken body to the resume loop") do |t|
      file = File.join(T.tmpdir, "g.bin")
      calls, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : rest(5000) }
      handle(via(fetch), READ).save(file, nil, { "progress" => ->(_p) { raise "CALLER-CALLBACK" } })
      t.assert_equal FULL, File.binread(file)
      t.assert_equal 2, calls.length
    end

    add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was") do |t|
      k = kept
      t.assert_equal "binary_truncated", k["err"].code
      before = k["bytes"].call
      [["no etag", { "etag" => nil }], ["a weak etag", { "etag" => 'W/"k1"' }],
        ["another etag", { "etag" => '"k2"' }], ["another first byte", nil],
        ["another total", { "content-range" => "bytes 5000-19999/30000" }],
        ["no total", { "content-range" => "bytes 5000-19999/*" }]].each do |name, over|
        _, fetch = scripted { over.nil? ? rest(4000) : rest(5000, over) }
        err = refused { handle(via(fetch), READ).save(k["file"], { "resume" => k["token"] }) }
        t.assert_equal "binary_resume_invalid", err.code, name
        t.assert_equal before, k["bytes"].call, name
        t.refute File.exist?(k["file"]), name
      end
      _, whole = scripted { answer(200, typed("etag" => '"k2"', "content-length" => RSIZE.to_s), FULL) }
      t.assert_equal "binary_changed",
        refused { handle(via(whole, { "restart" => false }), READ).save(k["file"], { "resume" => k["token"] }) }.code
      t.assert_equal before, k["bytes"].call
      elsewhere = k["token"].merge("match" => k["token"]["match"].merge("other" => "p2"))
      calls, fetch = scripted { rest(5000) }
      t.assert_equal "binary_resume_invalid",
        refused { handle(via(fetch), READ).save(k["file"], { "resume" => elsewhere }) }.code
      t.assert_equal 0, calls.length
      _, fetch = scripted { rest(5000, { "content-digest" => T::NET.sha("sha-256", FULL.byteslice(5000..)) }) }
      h = handle(via(fetch), READ)
      h.save(k["file"], { "resume" => k["token"] })
      t.assert_equal FULL, File.binread(k["file"])
      t.refute_equal true, h.info.dig("digest", "verified"), "a digest of the part verified the file"
      t.assert_equal [], partials(k["dir"])
    end

    add("H24: a continuation that sends more than it declared, or starts elsewhere, is final") do |t|
      k = kept
      more, fetch = scripted { rest(5000, {}, FULL.byteslice(5000..) + ("\0" * 100).b) }
      t.assert_equal "binary_truncated", refused { handle(via(fetch), READ).save(k["file"], { "resume" => k["token"] }) }.code
      t.assert_equal 1, more.length
      t.refute File.exist?(k["file"])
      dir = T.tmpdir
      calls, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : rest(6000) }
      t.assert_equal "binary_truncated", refused { handle(via(fetch), READ).save(File.join(dir, "g.bin")) }.code
      t.assert_equal 2, calls.length
      t.assert_equal [], Dir.children(dir)
    end

    add("H40: a continuation is checked as the first answer is: its media type and its coding") do |t|
      [["another media type", { "content-type" => "text/html" }], ["a coded answer", { "content-encoding" => "gzip" }]].each do |name, over|
        dir = T.tmpdir
        file = File.join(dir, "g.bin")
        calls, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : rest(5000, over) }
        err = refused { handle(via(fetch), READ).save(file, { "keepPartial" => true }) }
        t.assert_equal "binary_type_unexpected", err.code, name
        t.assert_equal 2, calls.length, name
        t.refute File.exist?(file), name
        t.assert_equal FULL.byteslice(0, 5000), File.binread(File.join(dir, err.resume["part"].to_s)),
          "#{name}: the continuation was written"

        bare = T.tmpdir
        _, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : rest(5000, over) }
        t.assert_equal "binary_type_unexpected", refused { handle(via(fetch), READ).save(File.join(bare, "g.bin")) }.code, name
        t.assert_equal [], Dir.children(bare), name

        k = kept
        before = k["bytes"].call
        _, fetch = scripted { rest(5000, over) }
        t.assert_equal "binary_type_unexpected",
          refused { handle(via(fetch), READ).save(k["file"], { "resume" => k["token"] }) }.code, name
        t.assert_equal before, k["bytes"].call, name
        t.refute File.exist?(k["file"]), name
      end
    end

    if T.has?("digest")
      add("H41: a digest on a resumed download is verified, or it does not count") do |t|
        part = ->(alg) { T::NET.sha(alg, FULL.byteslice(5000..)) }
        wrong = T::NET.sha("sha-256", "another file")
        resumed = lambda do |over, opts = {}|
          k = kept
          before = k["bytes"].call
          _, fetch = scripted { rest(5000, over) }
          h = handle(via(fetch, opts), READ)
          err = nil
          begin
            h.save(k["file"], { "resume" => k["token"] })
          rescue ProjectNameError => e
            err = e
          end
          { "k" => k, "h" => h, "err" => err, "before" => before }
        end

        r = resumed.call({ "content-digest" => wrong })
        t.assert_equal "binary_digest_mismatch", r["err"]&.code, "a wrong digest of the part passed"
        t.refute File.exist?(r["k"]["file"])

        r = resumed.call({ "content-digest" => part.call("sha-256") }, { "digest" => { "required" => true } })
        t.assert_equal "binary_digest_required", r["err"]&.code, "a digest of the part stood for the file"
        t.refute File.exist?(r["k"]["file"])
        t.assert_equal r["before"], r["k"]["bytes"].call

        r = resumed.call({ "content-digest" => part.call("sha-256") })
        t.assert_nil r["err"]
        t.refute_equal true, r["h"].info.dig("digest", "verified"), "a digest of the part verified the file"

        ["sha-256", "sha-512"].each do |alg|
          r = resumed.call({ "repr-digest" => T::NET.sha(alg, FULL) }, { "digest" => { "required" => true } })
          t.assert_nil r["err"], alg
          t.assert_equal FULL, File.binread(r["k"]["file"]), alg
          t.assert_equal({ "algorithm" => alg, "verified" => true }, r["h"].info["digest"], alg)
        end

        r = resumed.call({ "repr-digest" => wrong })
        t.assert_equal "binary_digest_mismatch", r["err"]&.code
        t.refute File.exist?(r["k"]["file"])

        dir = T.tmpdir
        _, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : rest(5000, { "content-digest" => wrong }) }
        t.assert_equal "binary_digest_mismatch", refused { handle(via(fetch), READ).save(File.join(dir, "g.bin")) }.code,
          "a continuation's wrong digest passed"
        t.assert_equal [], Dir.children(dir)
        _, fetch = scripted do |_u, _d, n|
          n == 1 ? cut(5000, { "repr-digest" => T::NET.sha("sha-256", FULL) }) :
            rest(5000, { "content-digest" => part.call("sha-256") })
        end
        h = handle(via(fetch), READ)
        h.save(File.join(dir, "g.bin"))
        t.assert_equal FULL, File.binread(File.join(dir, "g.bin"))
        t.assert_equal true, h.info["digest"]["verified"]
      end
    end

    add("H25: a kept partial that is a link, has another name, or other content is refused") do |t|
      k = kept
      t.assert_kind_of String, k["token"]["sha256"], "the token binds no content"
      before = k["bytes"].call
      victim = File.join(T.tmpdir, "victim.bin")
      resume = lambda do |file = k["file"], token = k["token"]|
        calls, fetch = scripted { rest(5000) }
        err = refused { handle(via(fetch), READ).save(file, { "resume" => token }) }
        t.assert_equal 0, calls.length
        err.code
      end

      File.binwrite(victim, before)
      File.rename(k["part"], k["part"] + ".away")
      File.symlink(victim, k["part"])
      t.assert_equal "binary_resume_invalid", resume.call, "a link"
      t.assert_equal before, File.binread(victim)
      File.unlink(k["part"])
      File.rename(k["part"] + ".away", k["part"])

      File.link(k["part"], victim + ".hard")
      t.assert_equal "binary_resume_invalid", resume.call, "a second link"
      File.unlink(victim + ".hard")

      other = before.dup
      other.setbyte(100, other.getbyte(100) ^ 0xff)
      File.binwrite(k["part"], other)
      t.assert_equal "binary_resume_invalid", resume.call, "other content"
      t.assert_equal other, k["bytes"].call
      File.binwrite(k["part"], before)

      t.assert_equal "binary_resume_invalid", resume.call(File.join(k["dir"], "z.bin")), "another destination"
      t.assert_equal "binary_resume_invalid",
        resume.call(File.join(k["dir"], File.basename(k["file"], File.extname(k["file"])))),
        "a destination it prefixes"
      t.assert_equal "binary_resume_invalid", resume.call(k["file"], k["token"].merge("sha256" => nil)), "no hash"
      t.assert_equal before, k["bytes"].call
      t.refute File.exist?(k["file"])
    end

    add("H25: a partial swapped for a link while it is written is never moved into place") do |t|
      k = kept
      victim = File.join(T.tmpdir, "victim.bin")
      File.write(victim, "VICTIM")
      swapped = false
      held = false
      _, fetch = scripted { rest(5000) }
      err = begin
        handle(via(fetch), READ).save(k["file"], { "resume" => k["token"] }, { "progress" => lambda do |_p|
          next if swapped || held
          # Windows refuses to rename a file another handle holds open.
          begin
            File.rename(k["part"], k["part"] + ".away")
          rescue Errno::EACCES
            held = true
            next
          end
          swapped = true
          File.symlink(victim, k["part"])
        end })
        nil
      rescue ProjectNameError => e
        e
      end
      if held
        T.say "binary: hardening: a partial held open cannot be renamed on this platform; the swap half is not run"
        t.assert_nil err
        t.assert_equal FULL, File.binread(k["file"])
      else
        t.assert swapped, "no progress was reported"
        t.assert_equal "binary_resume_invalid", err&.code
        t.refute File.exist?(k["file"]), "the destination was written"
      end
      t.assert_equal "VICTIM", File.read(victim)
    end

    add("H26: a failed save's token is on its error, and a later save of the slot keeps it") do |t|
      dir = T.tmpdir
      _, fetch = scripted do |_u, fetchdef, n|
        if n == 1
          cut(7000)
        elsif !ProjectNameUtilities.header_value(fetchdef["headers"], "range").empty?
          rest(7000)
        else
          answer(200, typed("etag" => '"k1"'), FULL)
        end
      end
      h = handle(via(fetch, { "attempts" => 1 }), READ)
      err = refused { h.save(File.join(dir, "a.bin"), { "keepPartial" => true }) }
      t.assert_equal 7000, err.resume&.dig("offset")
      t.refute_includes err.to_json, dir, "the error names a path"
      # The error masks a credential that the token's match holds.
      token = h.token
      t.assert_equal token, err.resume.merge("match" => token["match"])
      h.save(File.join(dir, "b.bin"))
      t.assert_equal token, h.token
      h.save(File.join(dir, "a.bin"), { "resume" => err.resume })
      t.assert_equal FULL, File.binread(File.join(dir, "a.bin"))
      t.assert_nil h.token
      t.assert_equal ["a.bin", "b.bin"], Dir.children(dir).sort
    end

    # The sink's file calls are faulted on the class whose methods it calls:
    # a module prepended to File, inert until a case arms it.
    module Faulted
      class << self
        attr_accessor :pwrite, :truncate, :pread
      end

      def pwrite(data, offset)
        hook = Faulted.pwrite
        hook.nil? ? super : hook.call(data, offset) { |d, o| super(d, o) }
      end

      def truncate(size)
        hook = Faulted.truncate
        hook.nil? ? super : hook.call(size) { |s| super(s) }
      end

      def pread(*args)
        hook = Faulted.pread
        hook.nil? ? super : hook.call(*args) { |*a| super(*a) }
      end
    end
    File.prepend(Faulted)

    # A file-system error that reaches the caller as the platform raised it.
    def self.raw
      yield
      raise "expected a refusal"
    rescue SystemCallError => e
      e
    end

    def self.faulted(hooks)
      hooks.each { |name, hook| Faulted.public_send("#{name}=", hook) }
      yield
    ensure
      hooks.each_key { |name| Faulted.public_send("#{name}=", nil) }
    end

    # A disk that fills: the first write passes, the second writes half of
    # what it is given, and every one after fails.
    def self.filling
      calls = 0
      lambda do |data, offset, &real|
        calls += 1
        raise Errno::ENOSPC if 2 < calls
        real.call(calls == 2 ? data.byteslice(0, data.bytesize / 2) : data, offset)
      end
    end

    # A truncation that fails, counting each one tried.
    def self.stuck(tried)
      lambda do |_size, &_real|
        tried << true
        raise Errno::EIO
      end
    end

    # The whole file, with a strong validator, a quarter at a time.
    def self.quarters
      Let.new(*(0...4).map { |i| FULL.byteslice(i * RSIZE / 4, RSIZE / 4) })
    end

    def self.entire(body, etag = '"k1"')
      answer(200, typed("etag" => etag, "content-length" => RSIZE.to_s), body)
    end

    add("H44: a write that fails partway through a chunk keeps the partial its token resumes") do |t|
      dir = T.tmpdir
      file = File.join(dir, "w.bin")
      _, fetch = scripted { entire(quarters) }
      err = faulted("pwrite" => filling) do
        refused { handle(via(fetch), READ).save(file, { "keepPartial" => true }) }
      end
      t.assert_equal "binary_path_refused", err.code, err.message
      token = err.resume
      t.assert token.is_a?(Hash) && 0 < token["offset"].to_i, "the error carries no token"
      part = File.join(dir, token["part"].to_s)
      t.assert File.exist?(part), "the token's partial is gone"
      held = File.size(part)
      t.assert_equal token["offset"], held, "the partial holds #{held} bytes, its token #{token['offset']}"
      _, resumed = scripted { rest(token["offset"]) }
      handle(via(resumed), READ).save(file, { "resume" => token })
      t.assert_equal FULL, File.binread(file)
      t.assert_empty partials(dir)
    end

    add("H44: a partial that cannot be rolled back is not kept") do |t|
      dir = T.tmpdir
      file = File.join(dir, "w.bin")
      _, fetch = scripted { entire(quarters) }
      h = handle(via(fetch), READ)
      tried = []
      err = faulted("pwrite" => filling, "truncate" => stuck(tried)) do
        refused { h.save(file, { "keepPartial" => true }) }
      end
      t.assert_equal "binary_path_refused", err.code, err.message
      t.assert_nil err.resume, "the error carries a token from #{err.resume&.dig('offset')}"
      t.assert_nil h.token, "the client holds a token for the slot"
      t.assert_empty partials(dir), "a partial is left beside the destination"
      t.refute File.exist?(file), "the destination was written"
      t.refute_empty tried, "the partial was never cut back"
    end

    add("H44: a restart whose truncation fails lets its answer go") do |t|
      dir = T.tmpdir
      restarted = quarters
      calls, fetch = scripted { |_u, _d, n| n == 1 ? cut(5000) : entire(restarted, '"k2"') }
      h = handle(via(fetch), READ)
      err = faulted("truncate" => stuck([])) do
        raw { h.save(File.join(dir, "g.bin"), { "keepPartial" => true }) }
      end
      t.assert_kind_of Errno::EIO, err
      t.assert_equal 2, calls.length
      t.assert_equal 1, restarted.released, "the restart's answer was let go #{restarted.released} time(s)"
      t.assert_empty partials(dir), "a partial is left beside the destination"
      t.assert_nil h.token, "the client holds a token for the slot"
    end

    if T.has?("digest")
      add("H44: a resume whose partial cannot be re-read lets its answer go") do |t|
        k = kept
        continued = Let.new(FULL.byteslice(5000..))
        armed = false
        _, fetch = scripted do
          armed = true
          rest(5000, { "repr-digest" => T::NET.sha("sha-256", FULL) }, continued)
        end
        unreadable = lambda do |*args, &real|
          raise Errno::EIO if armed
          real.call(*args)
        end
        err = faulted("pread" => unreadable) do
          raw { handle(via(fetch), READ).save(k["file"], { "resume" => k["token"] }) }
        end
        t.assert_kind_of Errno::EIO, err
        t.assert_equal 1, continued.released, "the continuation was let go #{continued.released} time(s)"
      end
    end

    # Every answer the loop leaves behind is let go once: a cut one before
    # the rest is asked for, a refused continuation as it fails, an aborted
    # one where the signal stopped it.
    add("every answer the loop leaves is let go once, a broken one before the rest is asked for") do |t|
      head = 5000
      problems = []
      expect = ->(good, what) { problems << what unless good }
      whole = ->(body) { answer(200, typed("etag" => '"k1"', "content-length" => RSIZE.to_s), body) }
      reset = -> { IOError.new("connection reset") }

      a = Let.new(FULL.byteslice(0, head), reset.call)
      b = Let.new(FULL.byteslice(head, head), reset.call)
      c = Let.new(FULL.byteslice(2 * head..))
      seen = []
      _, twice = scripted do |_u, _d, n|
        next whole.call(a) if n == 1
        seen << (n == 2 ? a : b).released
        n == 2 ? rest(head, {}, b) : rest(2 * head, {}, c)
      end
      file = File.join(T.tmpdir, "r.bin")
      handle(via(twice), READ).save(file)
      t.assert_equal FULL, File.binread(file), "the file is not the whole"
      expect.call(seen == [1, 1], "cut: released before each ask #{seen}")
      expect.call([a, b, c].map(&:released) == [1, 1, 1],
        "cut: released #{a.released}, #{b.released}, #{c.released}")

      d = Let.new(FULL.byteslice(0, head), reset.call)
      e = Let.new(FULL.byteslice(head + 1..))
      _, refused_rest = scripted { |_u, _d, n| n == 1 ? whole.call(d) : rest(head + 1, {}, e) }
      t.assert_equal "binary_truncated",
        refused { handle(via(refused_rest), READ).save(File.join(T.tmpdir, "r.bin")) }.code
      expect.call(d.released == 1 && e.released == 1, "refused: released #{d.released}, #{e.released}")

      f = Let.new(FULL.byteslice(0, head), FULL.byteslice(head..))
      stopped = false
      _, aborted = scripted { whole.call(f) }
      stop = refused do
        handle(via(aborted), READ).save(File.join(T.tmpdir, "r.bin"), nil,
          { "signal" => -> { stopped }, "progress" => ->(_p) { stopped = true } })
      end
      t.assert_equal "request_aborted", stop.code
      expect.call(f.released == 1, "aborted: released #{f.released}")

      g = Let.new(FULL.byteslice(0, head), -> { sleep 0.8; FULL.byteslice(head..) })
      h2 = Let.new(FULL.byteslice(head..))
      stall_seen = []
      _, stalled = scripted do |_u, _d, n|
        next whole.call(g) if n == 1
        stall_seen << g.released
        rest(head, {}, h2)
      end
      saved = File.join(T.tmpdir, "r.bin")
      handle(via(stalled, { "idle" => 200 }), READ).save(saved)
      t.assert_equal FULL, File.binread(saved), "the stalled file is not the whole"
      expect.call(stall_seen == [1] && g.released == 1 && h2.released == 1,
        "stall: at ask #{stall_seen}, released #{g.released}, #{h2.released}")

      s1 = Let.new(FULL.byteslice(0, head))
      s2 = Let.new(FULL.byteslice(head..))
      short_seen = []
      _, short = scripted do |_u, _d, n|
        next whole.call(s1) if n == 1
        short_seen << s1.released
        rest(head, {}, s2)
      end
      ended = File.join(T.tmpdir, "r.bin")
      handle(via(short), READ).save(ended)
      t.assert_equal FULL, File.binread(ended), "the short file is not the whole"
      expect.call(short_seen == [1] && s1.released == 1 && s2.released == 1,
        "short: at ask #{short_seen}, released #{s1.released}, #{s2.released}")
      t.assert_empty problems, problems.join("; ")
    end

    # A transport of the caller's may return an answer and an error at once.
    [["H46: an answer returned beside an error is let go", false],
      ["H46: an answer returned beside an error to a save's first request is let go", true]].each do |name, first|
      add(name) do |t|
        beside_error = lambda do |body|
          asked = 0
          fetch = lambda do |_u, _d|
            asked += 1
            next [cut(5000), nil] if !first && asked == 1
            answer = if body.nil?
                       nil
                     else
                       first ? entire(body) : rest(5000, {}, body)
                     end
            [answer, IOError.new("read: connection reset by peer")]
          end
          begin
            handle(via(fetch, { "attempts" => 2 }, {}, ONCE), READ).save(File.join(T.tmpdir, "e.bin"))
          rescue StandardError => e
            next [asked, e]
          end
          raise "expected a refusal"
        end
        failure = ->(err) { [err.class, err.is_a?(ProjectNameError) ? err.code : "", err.message] }
        _, alone = beside_error.call(nil)
        beside = Let.new(first ? FULL : FULL.byteslice(5000..))
        asked, err = beside_error.call(beside)
        t.assert_equal first ? 1 : 2, asked, "#{asked} request(s)"
        t.assert_equal failure.call(alone), failure.call(err), "the save failed otherwise than with the error alone"
        t.assert_equal 1, beside.released,
          "the answer returned beside the error was let go #{beside.released} time(s)"
      end
    end
  end

  def test_this_sdk_has_a_slot_to_harden
    skip "this SDK declares no binary slot" if T::NOSLOT
    refute_empty CASES, "no binary slot was found"
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_hardening_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      skip "this SDK declares no binary slot" if T::NOSLOT
      @@ran += 1
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# What the wire may do to a transfer: a server that closes early, a slow
# reader, a suffix range, a redirect to a request that carries a file. None
# of it may end the process or resolve a call wrongly. The transport reads
# on the caller's own thread, so a failure has nowhere to go but the call.
class ProjectNameBinaryTransportTest < Minitest::Test
  T = ProjectNameBinaryTest
  H = ProjectNameBinaryHardeningTest
  FILE = ("FILE-" + "y" * 995).b
  BIG = 1048576
  CUT = 200000
  WHOLE = (0...BIG).map { |i| (i * 13 + 5) & 255 }.pack("C*")

  @@ran = 0
  @@failed = 0

  # A listener that answers a whole read with a declared megabyte, sends a
  # part of it and closes; a range is answered in full.
  class Listener
    attr_reader :base, :asked

    def initialize(&serve)
      @asked = []
      @server = TCPServer.new("127.0.0.1", 0)
      @base = "http://127.0.0.1:#{@server.addr[1]}"
      @thread = Thread.new do
        loop do
          sock = @server.accept
          Thread.new(sock) do |s|
            begin
              head = +""
              while (line = s.gets("\r\n")) && line != "\r\n"
                head << line
              end
              # A client that gave up before its request was whole has asked nothing.
              serve.call(s, head, @asked) unless line.nil?
            rescue StandardError
              nil
            ensure
              s.close rescue nil
            end
          end
        end
      rescue IOError, SystemCallError
        nil
      end
    end

    def close
      @server.close rescue nil
      @thread.kill
    end
  end

  def self.media
    H::MEDIA
  end

  EARLY = Listener.new do |s, head, asked|
    range = head.match(/\r\nrange: *bytes=(\d+)-/i)
    asked << (range.nil? ? "" : range[1])
    start = range.nil? ? 0 : range[1].to_i
    part = WHOLE.byteslice(start..)
    lines = [range.nil? ? "HTTP/1.1 200 OK" : "HTTP/1.1 206 Partial Content", "content-type: #{media}",
      "content-length: #{part.bytesize}", 'etag: "t1"', "accept-ranges: bytes",
      "repr-digest: " + T::NET.sha("sha-256", WHOLE), "connection: close"]
    lines << "content-range: bytes #{start}-#{BIG - 1}/#{BIG}" unless range.nil?
    s.write(lines.join("\r\n") + "\r\n\r\n")
    s.write(range.nil? ? part.byteslice(0, CUT) : part)
    s.flush
  end

  FLOOD = Listener.new do |s, _head, _asked|
    s.write("HTTP/1.1 200 OK\r\ncontent-type: #{media}\r\ncontent-length: #{CUT}\r\nconnection: close\r\n\r\n")
    s.write(WHOLE.byteslice(0, CUT))
    s.flush
  end

  Minitest.after_run do
    if T.nothing?
      nil
    elsif T::NOSLOT
      T.lacking("transport", T::ANY)
    else
      puts "binary: transport ran #{@@ran} case(s), #{@@failed} failed"
    end
    EARLY.close
    FLOOD.close
  end

  CASES = []

  def self.add(name, &run)
    CASES << [name, run]
  end

  # A scripted system.fetch that also records the size of the body it is sent.
  def self.scripted(&reply)
    calls = []
    fetch = lambda do |url, fetchdef|
      body = fetchdef["body"]
      size = if body.nil?
               0
             elsif body.is_a?(String)
               body.bytesize
             else
               body.read.to_s.bytesize
             end
      calls << { "url" => url, "def" => fetchdef, "size" => size }
      [reply.call(url, fetchdef, calls.length), nil]
    end
    [calls, fetch]
  end

  def self.client(base, opts = {}, features = {})
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => base, "auth" => { "active" => false },
      "feature" => { "binary" => { "active" => true }.merge(opts) }.merge(features) }))
  end

  READ = H::READ
  WRITE = T::FOUND["write"].first
  MULTI = H::MULTI

  def self.slow(seconds, count)
    lambda do |chunk|
      count[0] += chunk.bytesize
      sleep seconds
    end
  end

  unless READ.nil?
    if T.has?("stream")
      add("H23: a body closed early under a slow reader fails the call, not the process") do |t|
        took = [0]
        err = H.refused { H.handle(client(EARLY.base), READ).pipe(slow(0.015, took)) }
        t.assert_equal "binary_truncated", err.code, err.message
        t.assert took[0] < BIG, "took #{took[0]}"
      end
    end

    if T.has?("fs")
      add("H23: a body closed early fails a save and leaves nothing behind") do |t|
        dir = T.tmpdir
        err = H.refused { H.handle(client(EARLY.base, { "attempts" => 1 }), READ).save(File.join(dir, "early.bin")) }
        t.assert_equal "binary_truncated", err.code, err.message
        t.assert_equal [], Dir.children(dir)
      end
    end

    if T.has?("fs") && T.has?("resume")
      add("H23: a body closed early is asked again from where it stopped, and completes") do |t|
        EARLY.asked.clear
        file = File.join(T.tmpdir, "resumed.bin")
        H.handle(client(EARLY.base), READ).save(file)
        t.assert_equal 2, EARLY.asked.length, EARLY.asked.inspect
        t.assert_equal "", EARLY.asked[0]
        t.assert 0 < EARLY.asked[1].to_i && EARLY.asked[1].to_i <= CUT, EARLY.asked.inspect
        t.assert_equal Digest::SHA256.digest(WHOLE), Digest::SHA256.digest(File.binread(file))
      end
    end

    add("a refusal keeps its status and a redirect is followed, whatever becomes of their text") do |t|
      why = '{"why":"held"}'
      say = lambda do |status, kind, text|
        "HTTP/1.1 #{status}\r\nconnection: close\r\ncontent-type: #{kind}\r\n\r\n".b + text.b
      end
      coded = lambda do |text|
        say.call("403 Forbidden",
          "application/json\r\ncontent-encoding: gzip\r\ncontent-length: #{text.bytesize}", text)
      end
      # What states no length has no end either.
      says = {
        "open" => say.call("403 Forbidden", "application/json", why), "coded" => coded.call(Zlib.gzip(why)),
        "cut" => say.call("403 Forbidden", "application/json\r\ncontent-length: 99", why),
        "false" => coded.call(why), "moved" => say.call("302 Found", "application/json\r\nlocation: /file", why),
        "file" => say.call("200 OK", "#{H::MEDIA}\r\ncontent-length: 4", "FILE"),
      }
      odd = Listener.new do |s, head, _asked|
        kind = head[%r{\A\S+ /(\w+)}, 1]
        s.write(says.fetch(kind))
        s.read unless kind == "cut"
      end
      reads = lambda do |path, limit|
        H.handle(client(odd.base + path, { "connect" => limit, "idle" => limit }, H::ONCE), READ).bytes
      end
      begin
        held = { "why" => "held" }
        { "/open" => held, "/cut" => held, "/coded" => held, "/false" => nil }.each do |path, body|
          err = H.refused { reads.call(path, 1000) }
          t.assert ["request_status", 403, body] == [err.code, err.status, err.result["body"]], "#{path}: #{err.inspect}"
        end
        breaks = Enumerator.new { |y| y << why && raise("cut") }
        fetch = ->(_url, _def) { [H.answer(403, { "content-type" => "application/json" }, breaks), nil] }
        err = H.refused { H.handle(H.via(fetch, {}, {}, H::ONCE), READ).bytes }
        t.assert_equal ["request_status", 403, held], [err.code, err.status, err.result["body"]]
        began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        t.assert_equal "FILE", reads.call("/moved", 20_000)
        t.assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 10
      ensure
        odd.close
      end
    end

    add("H28: a suffix range is answered whole, or refused") do |t|
      _, short = H.scripted do
        H.answer(206, H.typed("content-range" => "bytes 998-999/1000", "content-length" => "2"), FILE.byteslice(0, 2))
      end
      t.assert_equal "binary_truncated", H.refused { H.handle(H.via(short), READ).bytes({ "range" => { "last" => 100 } }) }.code
      _, whole = H.scripted do
        H.answer(206, H.typed("content-range" => "bytes 0-69/70", "content-length" => "70"), FILE.byteslice(0, 70))
      end
      t.assert_equal FILE.byteslice(0, 70), H.handle(H.via(whole), READ).bytes({ "range" => { "last" => 100 } })
    end

    if T.has?("stream")
      add("H30: the idle limit times the network, not a reader that waits") do |t|
        # Each reader waits once, half as long again as the limit; the three
        # run side by side.
        opts = { "idle" => 1000 }
        wait = 1.5
        streamed = Thread.new do
          got = 0
          H.handle(client(FLOOD.base, opts), READ).stream.each do |chunk|
            sleep wait if got.zero?
            got += chunk.bytesize
          end
          got
        end
        piped = Thread.new do
          took = 0
          H.handle(client(FLOOD.base, opts), READ).pipe(lambda do |chunk|
            sleep wait if took.zero?
            took += chunk.bytesize
          end)
          took
        end
        unread = Thread.new do
          stream = H.handle(client(FLOOD.base, opts), READ).stream
          sleep wait
          late = 0
          stream.each { |chunk| late += chunk.bytesize }
          late
        end
        t.assert_equal [CUT, CUT, CUT], [streamed, piped, unread].map(&:value)
      end
    end

    add("A11: a redirect's body is released, followed or refused") do |t|
      released = []
      body = lambda do |name|
        held = Object.new
        held.define_singleton_method(:each) { |&b| b&.call("x") }
        held.define_singleton_method(:close) { released << name }
        held
      end
      _, hop = H.scripted do |url|
        url.end_with?("/g") ? H.answer(200, H.typed, FILE) :
          { "status" => 302, "statusText" => "Found", "headers" => { "location" => "/g" }, "stream" => body.call("hop") }
      end
      t.assert_equal FILE, H.handle(H.via(hop), READ).bytes
      _, away = H.scripted do
        { "status" => 302, "statusText" => "Found", "headers" => { "location" => "http://elsewhere.test/f" },
          "stream" => body.call("away") }
      end
      t.assert_equal "binary_redirect_refused", H.refused { H.handle(H.via(away), READ).bytes }.code
      t.assert_equal ["hop", "away"], released
    end
  end

  if !READ.nil? && T::CONFIG["feature"].is_a?(Hash) && !T::CONFIG["feature"]["netsim"].nil?
    add("H38: a simulated body fault touches a transfer and nothing else") do |t|
      _, fetch = H.scripted do |url|
        url.include?("/plain") ? H.json('{"id":"p1","pad":"' + "z" * 40 + '"}') : H.answer(200, H.typed, FILE)
      end
      sdk = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://api.test", "auth" => { "active" => false }, "system" => { "fetch" => fetch },
        "feature" => { "binary" => { "active" => true },
          "netsim" => { "active" => true, "body" => { "cut" => { "after" => 10 }, "corrupt" => { "at" => 2 } } } } }))
      plain = sdk.direct({ "path" => "/plain" })
      t.assert_equal true, plain["ok"]
      t.assert_equal({ "id" => "p1", "pad" => "z" * 40 }, plain["data"])
      t.assert_equal "binary_truncated", H.refused { H.handle(sdk, READ).bytes }.code
      t.assert_equal FILE, H.handle(sdk, READ).bytes
    end
  end

  # A request that carries a file follows a 307 or 308 by the upload rule,
  # or fails; the redirect is never its answer.
  def self.redirected(t, type, &send)
    [307, 308].each do |status|
      near, fetch = scripted { |url| url.end_with?("/moved") ? H.json('{"id":"p1"}') : H.answer(status, { "location" => "/moved" }, "") }
      sdk = H.via(fetch)
      source = if T.has?("fs")
                 dir = T.tmpdir
                 File.binwrite(File.join(dir, "up.bin"), FILE)
                 sdk.binary.path(File.join(dir, "up.bin"), { "type" => type })
               else
                 sdk.binary.bytes(FILE, { "type" => type })
               end
      send.call(sdk, source)
      t.assert_equal ["http://api.test/moved"], near.drop(1).map { |c| c["url"] }, status.to_s
      t.assert_equal near[0]["size"], near[1]["size"], status.to_s
      t.assert FILE.bytesize <= near[1]["size"], status.to_s
      ["https://elsewhere.test/moved", nil].each do |location|
        far, fetch = scripted { H.answer(status, location.nil? ? {} : { "location" => location }, "") }
        sdk = H.via(fetch)
        err = H.refused { send.call(sdk, sdk.binary.bytes(FILE, { "type" => type })) }
        t.assert_equal "binary_redirect_refused", err.code, "#{status} #{location}"
        t.assert_equal 1, far.length
      end
    end
  end

  unless MULTI.nil?
    add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails") do |t|
      field = MULTI["point"]["body"]["fields"].find { |f| f["binary"] == true }
      redirected(t, (field["media"] || "application/octet-stream").to_s) do |sdk, source|
        sdk.public_send(MULTI["accessor"]).public_send(MULTI["op"],
          T.call_args(MULTI["point"], field["name"] => source))
      end
    end
  end

  unless WRITE.nil?
    add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails") do |t|
      redirected(t, (WRITE["point"]["body"]["media"] || "application/octet-stream").to_s) do |sdk, source|
        sdk.public_send(WRITE["accessor"]).public_send(WRITE["op"],
          T.call_args(WRITE["point"], "$body" => source))
      end
    end

    if T.has?("stream")
      # Net::HTTP sends an idempotent request again by itself, with what is left of its body.
      add("an operation's own stream is sent once where its server closes without an answer") do |t|
        quiet = Listener.new do |s, _head, asked|
          sent = +""
          sent << s.readpartial(4096) until sent.end_with?("0\r\n\r\n")
          asked << sent
        end
        begin
          sdk = client(quiet.base)
          H.refused do
            sdk.public_send(WRITE["accessor"]).public_send(WRITE["op"],
              T.call_args(WRITE["point"], "$body" => sdk.binary.stream(["FILE"])))
          end
          t.assert_equal ["4\r\nFILE\r\n0\r\n\r\n"], quiet.asked
        ensure
          quiet.close
        end
      end
    end

    # A slot that takes a file of any size at its own endpoint, by no link.
    own = T::FOUND["write"].find { |w| H.handle(client("http://127.0.0.1:9"), w).send(:link_of, "write").nil? }
    unless own.nil?
      limited = lambda do |t, kind, ms, &run|
        err = H.refused(&run)
        t.assert_equal ["timeout", { "kind" => kind, "ms" => ms }], [err.code, err.timeout], err.message
      end

      add("an upload from memory runs on past the connect limit while it moves") do |t|
        bytes = ("0123456789abcde" * 14_000).byteslice(0, 200_000)
        late = Listener.new do |s, head, asked|
          asked << [head[/^content-length: *(\d+)/i, 1], s.read(bytes.bytesize)]
          sleep 1.5
          s.write("HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: 2\r\n\r\n{}")
        end
        begin
          put = ->(opts) { H.handle(client(late.base, opts, H::ONCE), own).put(bytes) }
          put.call({ "connect" => 1000, "idle" => 20_000 })
          t.assert [["200000", bytes]] == late.asked, "its length and its bytes"
          limited.call(t, "idle", 300) { put.call({ "connect" => 20_000, "idle" => 300 }) }
        ensure
          late.close
        end
      end

      add("an upload from memory ends with its caller's signal") do |t|
        stopped = false
        # Reads bit by bit, and has the call cancelled by the first of them.
        slowly = Listener.new do |s, _head, asked|
          size = 0
          while (part = (s.readpartial(65_536) rescue nil))
            size += part.bytesize
            stopped = true
            sleep 0.01
          end
          asked << size
        end
        begin
          large = "x" * (1 << 24)
          h = H.handle(client(slowly.base, {}, H::ONCE), own)
          err = H.refused { h.put(large, nil, { "signal" => -> { stopped } }) }
          t.assert_equal "request_aborted", err.code
          400.times { slowly.asked.empty? ? sleep(0.05) : break }
          t.assert slowly.asked.fetch(0) < large.bytesize, "#{slowly.asked} bytes arrived"
        ensure
          slowly.close
        end
      end

      add("a connection that is never made ends at the connect limit") do |t|
        [[], ["timeout"], %w[timeout retry]].each do |on|
          more = on.select { |name| (T::CONFIG["feature"] || {}).key?(name) }
            .to_h { |name| [name, { "active" => true }] }
          # A listener that reads a line, as no handshake ends one.
          sdk = client(EARLY.base.sub("http:", "https:"), { "connect" => 300, "idle" => 20_000 }, H::ONCE.merge(more))
          sources = ["FILE"]
          # A retry sends no stream again.
          sources << sdk.binary.stream(["FILE"], { "size" => 4 }) if T.has?("stream") && on.size < 2
          sources.each { |source| limited.call(t, "connect", 300) { H.handle(sdk, own).put(source) } }
        end
      end

      add("a supplied fetch has the time that an upload from memory may take") do |t|
        put = lambda do |seconds, opts|
          _calls, fetch = scripted do
            sleep seconds
            H.json("{}")
          end
          H.handle(H.via(fetch, opts, {}, H::ONCE), own).put(FILE)
        end
        t.assert put.call(0.4, { "connect" => 100, "idle" => 20_000 })
        limited.call(t, "idle", 200) { put.call(5, { "connect" => 100, "idle" => 200 }) }
      end

      add("an upload answered before it was read whole ends with that answer") do |t|
        # More than the sockets take at once.
        large = "x" * (1 << 24)
        sources = [->(_sdk) { large }]
        [{ "size" => large.bytesize }, {}].each do |opts|
          sources << ->(sdk) { sdk.binary.stream([large], opts) } if T.has?("stream")
        end
        answers = [[413, "Content Too Large"], [200, "OK"], [-1, nil]]
        answers.product([true, false]).each do |(status, text), ends|
          early = Listener.new do |s, _head, _asked|
            head = "HTTP/1.1 #{status} #{text}\r\ncontent-type: application/json\r\ncontent-length: 2"
            s.write("#{head}\r\n\r\n{}") unless text.nil?
            # Else it just closes, and its system resets a connection that holds bytes unread.
            next unless ends
            s.close_write
            sleep 0.3
          end
          begin
            sources.each do |source|
              sdk = client(early.base)
              got = begin
                H.handle(sdk, own).put(source.call(sdk))
                200
              rescue ProjectNameError => e
                # Where no answer comes, what ended the sending stands.
                t.assert_match(/reset by peer|Broken pipe/, e.message) if text.nil?
                e.status
              end
              # Elsewhere than on Linux a reset can take the answer with it before it is read.
              t.assert(status == got || !RUBY_PLATFORM.include?("linux") && -1 == got, "#{status}, #{ends}: #{got}")
            end
          ensure
            early.close
          end
        end
      end
    end
  end

  def test_this_sdk_has_a_slot_to_send_over_the_wire
    skip "this SDK declares no binary slot" if T::NOSLOT
    refute_empty CASES, "no binary slot was found"
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_transport_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      skip "this SDK declares no binary slot" if T::NOSLOT
      @@ran += 1
      begin
        run.call(self)
      rescue Minitest::Skip
        raise
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# Upload sessions: every session entity this SDK has, in its dialect, against
# a listener that serves both dialects by path and misbehaves when a case
# asks it to, and against a scripted system.fetch.
class ProjectNameBinarySessionTest < Minitest::Test
  T = ProjectNameBinaryTest
  A = ProjectNameBinaryArgumentsTest
  SIZE = 5000
  SIGNED = "q8Zt4LmW2xYb"

  @@ran = 0
  @@failed = 0

  def self.content(seed)
    (0...SIZE).map { |i| (i * 13 + seed) & 255 }.pack("C*")
  end

  def self.client(base, opts = {}, sdkopts = {})
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => base, "auth" => { "active" => false } }.merge(sdkopts)
      .merge("feature" => { "binary" => { "active" => true }.merge(opts) })))
  end

  def self.sessions
    acc = T.accessors
    out = []
    T::CONFIG["entity"].keys.sort.each do |ename|
      accessor = acc[ename]
      next if accessor.nil? || !T.session?(T::PROBE.public_send(accessor))
      dialect = begin
        client("http://127.0.0.1:1").public_send(accessor).token["dialect"]
      rescue StandardError
        nil
      end
      create = ((T::CONFIG["entity"][ename]["op"] || {}).dig("create", "points") || [])[0]
      # An upload in parts has a suite of its own.
      next if create.nil? || [nil, "parts"].include?(dialect)
      out << { "entity" => ename, "accessor" => accessor, "dialect" => dialect,
        "path" => "/" + (create["parts"] || []).join("/") }
    end
    out
  end

  FOUND = sessions

  Minitest.after_run do
    if T.nothing?
      nil
    elsif FOUND.empty?
      T.lacking("session", "this SDK declares no upload session")
    else
      puts "binary: session ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  # The listener. It serves one request per connection, and takes what the
  # case planned for a request (its fault) under the lock as the request
  # arrives, before it answers a byte.
  LOCK = Mutex.new
  PLAN = { "fault" => nil }
  KEPT = {}
  PATCHES = []
  READS = []
  REASONS = { 200 => "OK", 201 => "Created", 204 => "No Content", 400 => "Bad Request",
    404 => "Not Found", 409 => "Conflict", 412 => "Precondition Failed", 500 => "Internal Server Error" }.freeze

  def self.dialect_of(url)
    FOUND.find { |f| url.start_with?(f["path"] + "/") || url == f["path"] }&.dig("dialect")
  end

  def self.reply(sock, status, headers, body = nil)
    text = body.nil? ? "" : JSON.generate(body)
    head = { "content-type" => "application/json" }.merge(headers).merge("content-length" => text.bytesize)
    sock.write("HTTP/1.1 #{status} #{REASONS[status] || 'X'}\r\n" +
      head.map { |k, v| "#{k}: #{v}\r\n" }.join + "connection: close\r\n\r\n" + text)
  end

  # What the listener answers, decided under the lock.
  def self.respond(method, url, headers, body, fault)
    dialect = dialect_of(url)
    own = dialect == "tus" ? { "tus-resumable" => "1.0.0" } : {}
    id = url[%r{/([^/]+)\z}, 1].to_s
    if method == "POST"
      spec = JSON.parse(body.empty? ? "{}" : body)
      id = "s#{KEPT.size}"
      location = fault == "elsewhere" ? OTHER + url + "/" + id + "?signature=" + SIGNED : url + "/" + id
      KEPT[id] = { "id" => id, "size" => spec["size"].to_i, "bytes" => "".b, "dialect" => dialect.to_s,
        "location" => location }
      return [201, { "location" => location }.merge(own), { "id" => id, "size" => KEPT[id]["size"], "offset" => 0 }]
    end
    k = KEPT[id]
    if k.nil? || fault == "expire" || (fault == "lapse" && method == "PATCH")
      return [404, {}, { "error" => "gone" }]
    end
    if method == "GET"
      READS << id
      out = own.dup
      out["upload-offset"] = k["bytes"].bytesize.to_s if k["dialect"] == "ietf"
      out["upload-limit"] = "max-append-size=1024" if fault == "limit"
      return [200, out, { "id" => id, "size" => k["size"], "offset" => k["bytes"].bytesize }]
    end
    PATCHES << { "headers" => headers, "length" => body.bytesize }
    type = headers["content-type"].to_s
    offset = headers["upload-offset"].to_s
    if k["dialect"] == "tus" && (headers["tus-resumable"] != "1.0.0" || type != "application/offset+octet-stream")
      return [412, own, nil]
    end
    if k["dialect"] == "ietf" && (headers["upload-draft-interop-version"] != "11" ||
        type != "application/partial-upload")
      return [400, {}, nil]
    end
    k["bytes"] << body.byteslice(0, 100) if fault == "advance"
    if !offset.match?(/\A\d+\z/) || offset.to_i != k["bytes"].bytesize
      out = own.merge("upload-offset" => k["bytes"].bytesize.to_s)
      out["upload-complete"] = "?0" if k["dialect"] == "ietf"
      return [409, out, nil]
    end
    k["bytes"] << body
    complete = k["bytes"].bytesize == k["size"]
    return [400, {}, nil] if k["dialect"] == "ietf" && complete != (headers["upload-complete"] == "?1")
    out = own.merge("upload-offset" => k["bytes"].bytesize.to_s)
    out["upload-complete"] = complete ? "?1" : "?0" if k["dialect"] == "ietf"
    [204, out, nil]
  end

  def self.serve(sock)
    method, url = sock.gets("\r\n").to_s.split(" ")
    url = url.to_s.split("?").first
    headers = {}
    while (line = sock.gets("\r\n")) && line != "\r\n"
      k, v = line.split(":", 2)
      headers[k.strip.downcase] = v.to_s.strip
    end
    length = headers["content-length"].to_i
    fault = LOCK.synchronize do
      planned = PLAN["fault"]
      PLAN["fault"] = nil if method == "PATCH" && %w[drop advance].include?(planned)
      planned
    end
    if fault == "drop" && method == "PATCH"
      got = sock.read([1000, length].min).to_s.b
      LOCK.synchronize do
        k = KEPT[url[%r{/([^/]+)\z}, 1].to_s]
        k["bytes"] << got.byteslice(0, 600) unless k.nil?
      end
      return
    end
    body = length > 0 ? sock.read(length).to_s.b : "".b
    status, out, data = LOCK.synchronize { respond(method, url, headers, body, fault) }
    reply(sock, status, out, data)
  end

  # On the address of every other listener here, whatever its URL says: the two
  # families that `localhost` can name may share a port number.
  def self.listen(&handler)
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        sock = server.accept
        Thread.new(sock) do |s|
          handler.call(s)
        rescue StandardError
          nil
        ensure
          s.close rescue nil
        end
      end
    rescue IOError, SystemCallError
      nil
    end
    [server, thread]
  end

  SERVER, ACCEPTOR = listen { |s| serve(s) }
  BASE = "http://127.0.0.1:#{SERVER.addr[1]}"
  ELSEWHERE, ELSEWHERE_ACCEPTOR = listen do |s|
    s.gets("\r\n")
    reply(s, 500, {}, nil)
  end
  OTHER = "http://localhost:#{ELSEWHERE.addr[1]}"

  Minitest.after_run do
    [SERVER, ELSEWHERE].each { |s| s.close rescue nil }
    [ACCEPTOR, ELSEWHERE_ACCEPTOR].each(&:kill)
  end

  def self.reset
    LOCK.synchronize do
      PLAN["fault"] = nil
      PATCHES.clear
      READS.clear
    end
  end

  def self.fault(name)
    LOCK.synchronize { PLAN["fault"] = name }
  end

  def self.opened(sdk, ref, size = SIZE)
    ent = sdk.public_send(ref["accessor"])
    ent.create({ "size" => size })
    ent
  end

  def self.stored(ent)
    LOCK.synchronize { KEPT[ent.data_get["id"]]&.dig("bytes")&.dup }
  end

  def self.plugin(ref)
    ref["dialect"] == "tus" ? "session-tus" : "session-rufh"
  end

  def self.refused(&block)
    T.refused(&block)
  end

  def self.chunks(content, size)
    (0...content.bytesize).step(size).map { |i| content.byteslice(i, size) }
  end

  # A caller's stream that says whether it was let go.
  class CallerStream
    attr_reader :closed, :given

    def initialize(total)
      @total = total
      @given = 0
      @closed = false
    end

    def each
      while @given < @total && !@closed
        chunk = ([@given & 255].pack("C") * 500).b
        @given += 500
        yield chunk
      end
    end

    def close
      @closed = true
    end
  end

  # A session server on system.fetch that keeps one upload and answers as its
  # dialect does, unless the case's script answers first.
  class Scripted
    attr_accessor :size, :bytes, :patches, :reads, :puts, :complete
    attr_reader :asked

    def initialize(ref, read: nil, append: nil, location: nil)
      @ref = ref
      @read = read
      @append = append
      @location = location
      @asked = ""
      @size = 0
      @bytes = "".b
      @patches = 0
      @reads = 0
      @puts = []
      @complete = false
    end

    def tus?
      @ref["dialect"] == "tus"
    end

    def done(complete)
      tus? ? {} : { "upload-complete" => complete ? "?1" : "?0" }
    end

    def say(said)
      status, headers, body = said
      out = { "content-type" => "application/json" }
      out["tus-resumable"] = "1.0.0" if tus?
      out.merge!(headers || {})
      res = { "status" => status, "statusText" => REASONS[status] || "X", "headers" => out }
      unless body.nil?
        text = JSON.generate(body)
        res["body"] = text
        res["json"] = -> { JSON.parse(text) }
      end
      [res, nil]
    end

    def fetch
      lambda do |url, fetchdef|
        method = (fetchdef["method"] || "GET").to_s.upcase
        given = fetchdef["body"]
        body = given.nil? ? "".b : given.is_a?(String) ? given.b : given.read.to_s.b
        header = ->(name) { ProjectNameUtilities.header_value(fetchdef["headers"], name) }
        if method == "POST"
          @size = JSON.parse(body.empty? ? "{}" : body)["size"].to_i
          @complete = tus? && @size.zero?
          @asked = url
          location = @location || "#{URI.parse(url).path}/s1"
          return say([201, { "location" => location }, { "id" => "s1", "size" => @size, "offset" => 0 }])
        end
        if method == "GET"
          @reads += 1
          scripted = @read&.call(self)
          return say(scripted) unless scripted.nil?
          return say([200, { "upload-offset" => @bytes.bytesize.to_s }.merge(done(@complete)),
            { "id" => "s1", "size" => @size, "offset" => @bytes.bytesize }])
        end
        @patches += 1
        @puts << header.call("upload-complete")
        offset = header.call("upload-offset").to_i
        last = header.call("upload-complete") == "?1"
        scripted = @append&.call(self, offset, body, last)
        return say(scripted) unless scripted.nil?
        return say([409, { "upload-offset" => @bytes.bytesize.to_s }]) if offset != @bytes.bytesize
        @bytes << body
        @complete = @bytes.bytesize == @size && (tus? || last)
        say([204, { "upload-offset" => @bytes.bytesize.to_s }.merge(done(@complete))])
      rescue StandardError => e
        [nil, e]
      end
    end
  end

  def self.scripted(ref, **script)
    Scripted.new(ref, **script)
  end

  def self.scripted_open(ref, s, opts = {}, size = SIZE, sdkopts = {})
    sdk = client("http://api.test", opts, sdkopts.merge("system" => { "fetch" => s.fetch }))
    ent = sdk.public_send(ref["accessor"])
    ent.create({ "size" => size })
    [sdk, ent]
  end

  def self.sha256(bytes)
    Digest::SHA256.base64digest(bytes)
  end

  def self.conflicted(t, why, &block)
    err = refused(&block)
    t.assert_equal "binary_session_conflict", err.code, "#{why}: #{err.message}"
    t.assert_equal 409, err.status, why
    err
  end

  CASES = []

  def self.add(name, &run)
    CASES << [name, run]
  end

  add("send() moves the whole source in chunks, with the dialect's own headers") do |t, ref|
    sdk = client(BASE, { "session" => { "chunk" => 1000 } })
    ent = opened(sdk, ref)
    seen = []
    t.assert_same ent, ent.send(content(1), nil, { "progress" => ->(p) { seen << p } })
    t.assert_equal content(1), stored(ent)
    t.assert_equal 5, PATCHES.length
    last = PATCHES.last["headers"]
    if ref["dialect"] == "tus"
      t.assert_equal "1.0.0", last["tus-resumable"]
    else
      t.assert_equal "?1", last["upload-complete"]
      t.assert_equal "?0", PATCHES.first["headers"]["upload-complete"]
    end
    t.assert_equal SIZE, seen.last["count"]
  end

  # The arguments outside their path that both endpoints send() calls declare.
  def self.session_args(ref)
    ops = T::CONFIG["entity"][ref["entity"]]["op"]
    append = %w[update patch create].flat_map { |opname| T.points(ops, opname) }.find { |p| T.raw_binary?(p["body"]) }
    key = ->(arg) { arg.values_at("kind", "name", "wire") }
    others = A.slot_args(append).map(&key)
    A.slot_args(T.points(ops, "load").first).select { |arg| others.include?(key.call(arg)) }
  end

  add("send() takes the arguments its entity's match holds") do |t, ref|
    args = session_args(ref)
    s = scripted(ref)
    inner = s.fetch
    sent = []
    s.define_singleton_method(:fetch) do
      lambda do |url, fetchdef|
        unless fetchdef["method"].to_s.upcase == "POST"
          sent << A.carried(url, fetchdef["headers"], args)
          t.assert_equal "t1", ProjectNameUtilities.header_value(fetchdef["headers"], "x-trace")
        end
        inner.call(url, fetchdef)
      end
    end
    _, ent = scripted_open(ref, s, { "session" => { "chunk" => 2000 } })
    ent.match_set(ent.match_get.merge(A.named(args)))
    ent.send(content(16), nil, { "headers" => { "x-trace" => "t1" } })
    t.assert_equal SIZE, s.bytes.bytesize
    t.assert s.reads.positive? && s.patches.positive?, "#{s.reads} #{s.patches}"
    t.assert_equal [A.expected(args)] * (s.reads + s.patches), sent
  end

  add("the session's size is its record's, and its offset what the answer's header states first") do |t, ref|
    next unless T.has?("stream")
    s = scripted(ref, read: lambda do |one|
      [200, { "upload-offset" => one.bytes.bytesize.to_s }.merge(one.done(one.complete)),
       { "id" => "s1", "size" => SIZE, "offset" => 7 }]
    end)
    sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 2000 } })
    ent.send(sdk.binary.stream(chunks(content(17), 500)))
    t.assert_equal content(17), s.bytes
  end

  add("a dropped append resumes from the offset the server holds") do |t, ref|
    next unless T.has?("fs")
    file = File.join(T.tmpdir, "up.bin")
    File.binwrite(file, content(2))
    sdk = client(BASE, { "session" => { "chunk" => 2000 } })
    ent = opened(sdk, ref)
    fault("drop")
    ent.send(sdk.binary.path(file))
    t.assert_equal content(2), stored(ent)
  end

  add("a stream source that failed after bytes left is spent, never buffered") do |t, ref|
    next unless T.has?("stream")
    sdk = client(BASE, { "session" => { "chunk" => 2000 } })
    ent = opened(sdk, ref)
    fault("drop")
    src = sdk.binary.stream(chunks(content(3), 500), { "size" => SIZE })
    t.assert_equal "binary_source_spent", refused { ent.send(src) }.code
    t.assert_equal 1, READS.length
  end

  add("a 409 moves the append to the offset read after it") do |t, ref|
    sdk = client(BASE, { "session" => { "chunk" => 1000 } })
    ent = opened(sdk, ref)
    fault("advance")
    ent.send(content(4))
    t.assert_equal content(4), stored(ent)
    t.assert_equal 2, READS.length
  end

  add("an expired session is final, with its status") do |t, ref|
    %w[expire lapse].each do |lapse|
      sdk = client(BASE)
      ent = opened(sdk, ref)
      fault(lapse)
      err = refused { ent.send(content(5)) }
      t.assert_equal "binary_session_expired", err.code, lapse
      t.assert_equal 404, err.status, lapse
      fault(nil)
    end
  end

  add("a token resumes the session in another client") do |t, ref|
    sdk = client(BASE, { "session" => { "chunk" => 2000, "attempts" => 1 } })
    ent = opened(sdk, ref)
    fault("drop")
    t.refute_nil refused { ent.send(content(6)) }
    token = JSON.parse(JSON.generate(ent.token))
    t.assert_equal "session", token["binary$"]
    t.assert_equal ref["entity"], token["entity"]
    again = client(BASE, { "session" => { "chunk" => 2000 } }).public_send(ref["accessor"]).resume(token)
    again.send(content(6))
    t.assert_equal content(6), LOCK.synchronize { KEPT[token["match"]["id"]]["bytes"].dup }
  end

  add("a token on the server its operations declare resumes there") do |t, ref|
    points = T::CONFIG["entity"][ref["entity"]]["op"].values.flat_map { |op| op["points"] }
    held = points.map { |point| point["servers"] }
    points.each { |point| point["servers"] = [{ "url" => BASE }] }
    begin
      own = -> { client("", { "session" => { "chunk" => 2000, "attempts" => 1 } }).public_send(ref["accessor"]) }
      ent = own.call
      ent.create({ "size" => SIZE })
      fault("drop")
      t.refute_nil refused { ent.send(content(10)) }
      token = JSON.parse(JSON.generate(ent.token))
      t.assert token["url"].start_with?(BASE), token["url"]
      own.call.resume(token).send(content(10))
      t.assert_equal content(10), LOCK.synchronize { KEPT[token["match"]["id"]]["bytes"].dup }
      t.assert_equal "binary_resume_invalid",
        refused { own.call.resume(token.merge("url" => "#{OTHER}/x")) }.code
    ensure
      points.zip(held) { |point, servers| servers.nil? ? point.delete("servers") : point["servers"] = servers }
    end
  end

  add("a token for another entity, or none, is refused") do |t, ref|
    ent = client(BASE).public_send(ref["accessor"])
    [nil,
     { "binary$" => "session", "entity" => "other", "dialect" => ref["dialect"], "match" => {}, "offset" => 0 },
     { "binary$" => "session", "entity" => ref["entity"], "dialect" => ref["dialect"], "match" => { "id" => {} },
       "offset" => 0 },
     { "binary$" => "session", "entity" => ref["entity"], "dialect" => ref["dialect"], "match" => {},
       "offset" => -1 }].each do |token|
      t.assert_equal "binary_resume_invalid", refused { ent.resume(token) }.code, JSON.generate(token)
    end
  end

  add("a session on another origin is refused, and its URL is a secret") do |t, ref|
    sdk = client(BASE)
    fault("elsewhere")
    ent = opened(sdk, ref)
    fault(nil)
    told = LOCK.synchronize { KEPT[ent.data_get["id"]]["location"] }
    clean = sdk.get_utility.clean
    t.refute_includes JSON.generate(clean.call(sdk.get_root_ctx, { "told" => told })), told
    masked = lambda do |own|
      forms = [told, told.delete_prefix("http://"), "signature=#{SIGNED}", SIGNED]
      t.assert_equal ["[redacted]"] * 4, clean.call(own.get_root_ctx, forms)
    end
    masked.call(sdk)
    t.assert_equal "binary_redirect_refused", refused { ent.send(content(7)) }.code
    url = ent.token["url"]
    t.assert url.start_with?(OTHER), url
    t.refute_includes JSON.generate(clean.call(sdk.get_root_ctx, { "url" => url })), url
    t.assert_equal told, url
    later = client(BASE, { "hosts" => ["localhost"] })
    later.public_send(ref["accessor"]).resume(ent.token)
    masked.call(later)
  end

  add("write: false refuses before any request") do |t, ref|
    ent = opened(client(BASE, { "write" => false }), ref)
    LOCK.synchronize { PATCHES.clear }
    t.assert_equal "binary_denied", refused { ent.send(content(8)) }.code
    t.assert_equal 0, PATCHES.length
  end

  add("a server's max-append-size bounds each append") do |t, ref|
    next unless ref["dialect"] == "ietf"
    sdk = client(BASE, { "session" => { "chunk" => 4000 } })
    ent = opened(sdk, ref)
    fault("limit")
    ent.send(content(9))
    t.assert PATCHES.all? { |p| p["length"] <= 1024 }, PATCHES.map { |p| p["length"] }.inspect
    t.assert_equal content(9), stored(ent)
  end

  add("send() names the dialect's plugin when the SDK lacks it") do |t, ref|
    next if T.has?(plugin(ref))
    ent = opened(client(BASE), ref)
    err = refused { ent.send(content(10)) }
    t.assert_equal "binary_feature_inactive", err.code
    t.assert_includes err.message, plugin(ref) + " plugin"
  end

  add("H32: an append answered with an offset past what it sent is refused for good") do |t, ref|
    s = scripted(ref, append: lambda { |s, _offset, body, _last|
      s.bytes << body
      [204, { "upload-offset" => SIZE.to_s }]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
    conflicted(t, "offset past the bytes sent") { ent.send(content(11)) }
    t.assert_equal 1, s.patches
    t.assert_equal 1000, s.bytes.bytesize
  end

  add("H32: an offset read past the size is refused before any append") do |t, ref|
    s = scripted(ref, read: ->(s) { [200, { "upload-offset" => "999999" }, { "id" => "s1", "size" => s.size, "offset" => 999999 }] })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
    conflicted(t, "read past the size") { ent.send(content(12)) }
    t.assert_equal 0, s.patches
  end

  add("H32: an offset that does not fit a safe integer is refused, read or answered") do |t, ref|
    huge = "99999999999999999999"
    read = scripted(ref, read: ->(s) { [200, { "upload-offset" => huge }, { "id" => "s1", "size" => s.size }] })
    _sdk, first = scripted_open(ref, read)
    conflicted(t, "read") { first.send(content(13)) }
    t.assert_equal 0, read.patches
    answered = scripted(ref, append: ->(_s, _offset, _body, _last) { [204, { "upload-offset" => huge }] })
    _sdk, second = scripted_open(ref, answered, { "session" => { "chunk" => 1000 } })
    t.assert_match(/safe integer/, conflicted(t, "answered") { second.send(content(13)) }.message)
    t.assert_equal 1, answered.patches
  end

  add("H32: a 409 is judged by the offset read after it, never by its own header") do |t, ref|
    s = scripted(ref, append: ->(_s, _offset, _body, _last) { [409, { "upload-offset" => SIZE.to_s }] })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000, "attempts" => 3 } })
    refused { ent.send(content(14)) }
    t.assert_equal 0, s.bytes.bytesize
    t.assert_equal 3, s.patches
    t.assert_equal 3, s.reads
  end

  add("H32: an append answered without the offset it reached is refused") do |t, ref|
    s = scripted(ref, append: lambda { |s, _offset, body, _last|
      s.bytes << body
      [204, {}]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
    t.assert_match(/without the offset/, conflicted(t, "no offset") { ent.send(content(15)) }.message)
    t.assert_equal 1, s.patches
  end

  add("H32: an offset short of what was sent is continued from") do |t, ref|
    s = scripted(ref, append: lambda { |s, offset, body, last|
      next nil if offset != s.bytes.bytesize
      taken = body.bytesize <= 100 ? body : body.byteslice(0, body.bytesize - 100)
      s.bytes << taken
      s.complete = s.bytes.bytesize == s.size && (s.tus? || last)
      [204, { "upload-offset" => s.bytes.bytesize.to_s }.merge(s.done(s.complete))]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
    ent.send(content(16))
    t.assert_equal content(16), s.bytes
  end

  add("H32: an append the server takes no bytes of is a failure") do |t, ref|
    s = scripted(ref, append: lambda { |s, _offset, _body, _last|
      20 < s.patches ? [410, {}, {}] : [204, { "upload-offset" => s.bytes.bytesize.to_s }.merge(s.done(false))]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000, "attempts" => 3 } })
    conflicted(t, "no advance") { ent.send(content(17)) }
    t.assert_equal 3, s.patches
  end

  add("H32: an empty source completes the session the dialect's way") do |t, ref|
    (T.has?("stream") ? [false, true] : [false]).each do |streamed|
      s = scripted(ref)
      sdk, ent = scripted_open(ref, s, {}, 0)
      t.assert_same ent, ent.send(streamed ? sdk.binary.stream([], { "size" => 0 }) : "".b)
      t.assert_equal(ref["dialect"] == "ietf" ? ["?1"] : [], s.puts)
      t.assert s.complete, "the server does not hold the upload complete"
    end
  end

  add("a stream that declares no bytes and gives some is refused by send()") do |t, ref|
    next unless T.has?("stream")
    s = scripted(ref)
    sdk, ent = scripted_open(ref, s, {}, 0)
    source = sdk.binary.stream(["abc".b], { "size" => 0 })
    t.assert_equal "binary_source_refused", refused { ent.send(source) }.code
    t.assert_equal 0, s.patches
  end

  add("H32: the IETF upload ends only when the server says it is complete") do |t, ref|
    next unless ref["dialect"] == "ietf"
    unconfirmed = scripted(ref, append: lambda { |s, offset, body, last|
      next nil if offset != s.bytes.bytesize
      s.bytes << body
      [204, { "upload-offset" => s.bytes.bytesize.to_s }.merge(last ? { "upload-complete" => "?0" } : {})]
    })
    _sdk, first = scripted_open(ref, unconfirmed, { "session" => { "chunk" => 1000 } })
    conflicted(t, "unconfirmed") { first.send(content(18)) }
    t.assert_equal 2, unconfirmed.reads

    confirmed = scripted(ref, append: lambda { |s, offset, body, last|
      next nil if offset != s.bytes.bytesize
      s.bytes << body
      s.complete = last
      last ? [200, { "upload-complete" => "?1" }, { "id" => "s1" }] :
        [204, { "upload-offset" => s.bytes.bytesize.to_s }]
    })
    _sdk, second = scripted_open(ref, confirmed, { "session" => { "chunk" => 1000 } })
    t.assert_same second, second.send(content(18))
    t.assert_equal content(18), confirmed.bytes
  end

  add("H32: an IETF append answered with Upload-Complete alone took all it was sent") do |t, ref|
    next unless ref["dialect"] == "ietf"
    s = scripted(ref, append: lambda { |s, offset, body, last|
      next nil if offset != s.bytes.bytesize
      s.bytes << body
      s.complete = last
      [204, s.done(last)]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
    t.assert_same ent, ent.send(content(18))
    t.assert_equal content(18), s.bytes
    t.assert_equal [5, 1], [s.patches, s.reads]
  end

  add("H32: an IETF upload whose target refuses it is over") do |t, ref|
    next unless ref["dialect"] == "ietf"
    [[403, 1], [422, 5]].each do |status, at|
      s = scripted(ref, append: lambda { |s, _offset, body, _last|
        next nil if at != s.patches
        s.bytes << body
        s.complete = true
        [status, s.done(true), { "message" => "refused" }]
      })
      sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
      t.assert_equal status, refused { ent.send(content(18)) }.status
      again = conflicted(t, "sent again") { ent.send(content(18)) }
      t.assert_match(/ended with HTTP #{status}/, again.message)
      t.assert_equal [at, 1], [s.patches, s.reads], "requests after #{status}"
      token = JSON.parse(JSON.generate(ent.token))
      t.assert_equal status, token["refused"]
      t.assert_equal "binary_resume_invalid", refused { sdk.public_send(ref["accessor"]).resume(token) }.code
    end
  end

  add("H32: an IETF upload that is complete before its last byte is refused") do |t, ref|
    next unless ref["dialect"] == "ietf"
    early = lambda do |patches, **script|
      s = scripted(ref, **script)
      _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
      t.assert_match(/before its last byte/, conflicted(t, "complete early") { ent.send(content(18)) }.message)
      t.assert_equal [patches, 1], [s.patches, s.reads]
    end
    [{ "upload-offset" => "1000" }, {}].each do |stated|
      early.call(1, append: ->(s, _offset, _body, _last) { [204, stated.merge(s.done(true))] })
    end
    early.call(0, read: lambda { |s|
      [200, { "upload-offset" => "1000" }.merge(s.done(true)), { "id" => "s1", "size" => s.size, "offset" => 1000 }]
    })
  end

  add("H32: a parameter on a header of the IETF dialect changes nothing") do |t, ref|
    next unless ref["dialect"] == "ietf"
    stated = lambda do |s|
      { "upload-offset" => "#{s.bytes.bytesize};a=1", "upload-length" => "#{s.size};a",
        "upload-complete" => (s.complete ? "?1" : "?0") + ';a="b;c"',
        "upload-limit" => 'max-size=9000;a, max-append-size=2000;a="b"' }
    end
    s = scripted(ref, read: ->(s) { [200, stated.call(s), { "id" => "s1", "offset" => s.bytes.bytesize }] },
      append: lambda { |s, offset, body, last|
        next nil if offset != s.bytes.bytesize
        s.bytes << body
        s.complete = last
        [204, stated.call(s)]
      })
    _sdk, ent = scripted_open(ref, s)
    t.assert_same ent, ent.send(content(18))
    t.assert_equal content(18), s.bytes
    t.assert_equal [3, 1], [s.patches, s.reads]
  end

  add("H33: a server that rewinds after every success fails within attempts") do |t, ref|
    s = scripted(ref, append: lambda { |s, offset, body, _last|
      next nil if 50 < s.patches
      if offset != 0
        s.bytes = "".b
        next [409, { "upload-offset" => "0" }]
      end
      s.bytes = body.dup
      [204, { "upload-offset" => s.bytes.bytesize.to_s }.merge(s.done(false))]
    })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000, "attempts" => 3 } })
    conflicted(t, "rewinds") { ent.send(content(19)) }
    t.assert s.patches <= 6, "appends sent: #{s.patches}"
  end

  add("H22: a progress callback that raises, or answers anything, changes nothing in send()") do |t, ref|
    sources = [["bytes", ->(_sdk) { content(20) }]]
    if T.has?("stream")
      sources << ["stream", ->(sdk) { sdk.binary.stream(chunks(content(20), 500), { "size" => SIZE }) }]
    end
    sources.each do |kind, make|
      [-> { raise "caller bug" }, -> { Object.new }].each do |progress|
        s = scripted(ref)
        sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
        calls = 0
        t.assert_same ent, ent.send(make.call(sdk), nil, { "progress" => lambda { |_p|
          calls += 1
          progress.call
        } }), kind
        t.assert_equal content(20), s.bytes, kind
        t.assert_equal 1, s.reads, kind
        t.assert 0 < calls, kind
      end
    end
  end

  add("H22: a progress callback that raises does not cut a put()'s body") do |t, ref|
    write = T::FOUND["write"].first
    next if ref != FOUND.first || write.nil?
    whole = ([7].pack("C") * 70000).b
    file = File.join(T.tmpdir, "up.bin")
    File.binwrite(file, whole)
    sources = []
    sources << ["stream", ->(sdk) { sdk.binary.stream(chunks(whole, 7000), { "size" => whole.bytesize }) }] if T.has?("stream")
    sources << ["path", ->(sdk) { sdk.binary.path(file) }] if T.has?("fs")
    sources.each do |kind, make|
      arrived = []
      fetch = lambda do |_url, fetchdef|
        given = fetchdef["body"]
        arrived << (given.nil? ? 0 : given.is_a?(String) ? given.bytesize : given.read.to_s.bytesize)
        [{ "status" => 200, "statusText" => "OK", "headers" => { "content-type" => "application/json" },
           "body" => "{}", "json" => -> { {} } }, nil]
      end
      sdk = client("http://api.test", {}, { "system" => { "fetch" => fetch } })
      ent, h = T.handle(sdk, write)
      t.assert_same ent, h.put(make.call(sdk), nil, { "progress" => ->(_p) { raise "caller bug" } }), kind
      t.assert_equal [whole.bytesize], arrived, kind
    end
  end

  add("H35: send() lets the caller's stream go, whatever the end") do |t, ref|
    next unless T.has?("stream")
    [410, 413].each do |status|
      s = scripted(ref, append: ->(_s, _offset, _body, _last) { [status, {}, {}] })
      sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
      stream = CallerStream.new(SIZE)
      t.refute_nil refused { ent.send(sdk.binary.stream(stream, { "size" => SIZE })) }
      t.assert stream.closed, "#{status}: the caller's stream was kept"
    end
    unread = scripted(ref, read: ->(_s) { [410, {}, {}] })
    sdk, ent = scripted_open(ref, unread)
    stream = CallerStream.new(SIZE)
    t.assert_equal "binary_session_expired", refused { ent.send(sdk.binary.stream(stream, { "size" => SIZE })) }.code
    t.assert stream.closed, "the unread stream was kept"

    s = scripted(ref)
    sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } }, 3000)
    stream = CallerStream.new(SIZE)
    t.assert_same ent, ent.send(sdk.binary.stream(stream), { "size" => 3000 })
    t.assert_equal 3000, s.bytes.bytesize
    t.assert stream.closed, "the longer stream was kept after the send"
  end

  # A session the server dropped after its first append, and its token.
  def self.dropped(t, ref, whole)
    s = scripted(ref, append: ->(s, _offset, _body, _last) { s.patches == 2 ? [500, {}, {}] : nil })
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000, "attempts" => 1 } })
    t.refute_nil refused { ent.send(whole) }
    [s, JSON.parse(JSON.generate(ent.token))]
  end

  add("H36: a resumed session refuses a source of another size") do |t, ref|
    s, token = dropped(t, ref, content(21))
    t.assert_equal 1000, token["offset"]
    again = client("http://api.test", {}, { "system" => { "fetch" => s.fetch } }).public_send(ref["accessor"])
    patches = s.patches
    t.assert_equal "binary_resume_invalid", refused { again.resume(token).send(content(21) * 2) }.code
    t.assert_equal "binary_resume_invalid", refused { again.resume(token).send(content(21), { "size" => 6000 }) }.code
    t.assert_equal patches, s.patches

    fresh = scripted(ref)
    _sdk, ent = scripted_open(ref, fresh)
    t.assert_equal "binary_source_refused", refused { ent.send(content(21), { "size" => 6000 }) }.code
    told = scripted(ref, read: lambda { |s|
      [200, { "upload-offset" => "0", "upload-length" => "6000" }, { "id" => "s1", "size" => s.size, "offset" => 0 }]
    })
    _sdk, opened = scripted_open(ref, told)
    t.assert_equal "binary_source_refused", refused { opened.send(content(21)) }.code
    t.assert_equal 0, fresh.patches + told.patches
  end

  add("H36: a resumed session refuses a source of other content, and takes its own") do |t, ref|
    s, token = dropped(t, ref, content(22))
    t.assert_equal sha256(content(22).byteslice(0, 1000)), token["sha256"]
    again = client("http://api.test", { "session" => { "chunk" => 1000 } },
      { "system" => { "fetch" => s.fetch } }).public_send(ref["accessor"])
    patches = s.patches
    t.assert_equal "binary_resume_invalid", refused { again.resume(token).send(content(23)) }.code
    t.assert_equal patches, s.patches
    resumed = again.resume(token)
    t.assert_same resumed, resumed.send(content(22))
    t.assert_equal content(22), s.bytes
    t.assert_equal sha256(content(22)), resumed.token["sha256"]
  end

  add("H39: a token naming credentials, another scheme or an unlisted origin is refused") do |t, ref|
    token = lambda do |extra|
      { "binary$" => "session", "entity" => ref["entity"], "dialect" => ref["dialect"],
        "match" => { "id" => "s1" }, "offset" => 0, "size" => 10 }.merge(extra)
    end
    ent = client("http://api.test", { "hosts" => ["cdn.test"] }).public_send(ref["accessor"])
    [
      { "url" => "http://user:pw@api.test/upload/s1" },
      { "url" => "ftp://api.test/upload/s1" },
      { "url" => "ftp://cdn.test/upload/s1" },
      { "url" => "javascript:alert(1)" },
      { "url" => "http://elsewhere.test/upload/s1" },
      { "offset" => 11 },
      { "sha256" => "not a digest" },
    ].each do |extra|
      t.assert_equal "binary_resume_invalid", refused { ent.resume(token.call(extra)) }.code, JSON.generate(extra)
    end
    ["http://api.test/upload/s1", "https://cdn.test/upload/s1"].each do |url|
      t.assert_equal url, ent.resume(token.call({ "url" => url })).token["url"]
    end
  end

  add("H39: a session whose Location is a query alone keeps the path of its create") do |t, ref|
    s = scripted(ref, location: "?upload_id=s1")
    _, ent = scripted_open(ref, s)
    t.assert_equal "#{s.asked.split("?").first}?upload_id=s1", ent.token["url"]
  end

  add("H39: resume() makes the token's URL and record a secret of the client") do |t, ref|
    sdk = client("http://api.test")
    url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
    id = "CAPID-o9i8u7y6t5"
    sdk.public_send(ref["accessor"]).resume({ "binary$" => "session", "entity" => ref["entity"],
      "dialect" => ref["dialect"], "match" => { "id" => id }, "offset" => 0, "url" => url })
    seen = JSON.generate(sdk.get_utility.clean.call(sdk.get_root_ctx, { "url" => url, "id" => id }))
    t.assert !seen.include?("CAPSIG") && !seen.include?(id), seen
  end

  add("H39: an append limit below the floor is refused; a limit of zero is none") do |t, ref|
    next unless ref["dialect"] == "ietf"
    [["500", 0], ["0", 5]].each do |limit, patches|
      s = scripted(ref, read: lambda { |s|
        [200, { "upload-offset" => s.bytes.bytesize.to_s, "upload-limit" => "max-append-size=#{limit}" }
          .merge(s.done(s.complete)), { "id" => "s1", "size" => s.size, "offset" => s.bytes.bytesize }]
      })
      _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 1000 } })
      if limit == "500"
        t.assert_includes conflicted(t, "limit") { ent.send(content(24)) }.message, "500"
      else
        ent.send(content(24))
      end
      t.assert_equal patches, s.patches, "max-append-size=#{limit}"
    end
  end

  add("a chunk option of 0 takes the default chunk") do |t, ref|
    s = scripted(ref)
    _sdk, ent = scripted_open(ref, s, { "session" => { "chunk" => 0 } })
    ent.send(content(25))
    t.assert_equal 1, s.patches
    t.assert_equal content(25), s.bytes
  end

  add("a source in a field the operation does not declare binary is refused, unsent") do |t, ref|
    s = scripted(ref)
    sdk = client("http://api.test", {}, { "system" => { "fetch" => s.fetch } })
    err = refused { sdk.public_send(ref["accessor"]).create({ "size" => 5, "note" => sdk.binary.bytes("x") }) }
    t.assert_equal "binary_source_refused", err.code
    t.assert_equal 0, s.size
  end

  add("a source that changes, says more than it has, or is spent is refused") do |t, ref|
    write = T::FOUND["write"].first
    next if ref != FOUND.first || write.nil?
    calls = []
    fetch = lambda do |_url, fetchdef|
      given = fetchdef["body"]
      calls << (given.nil? ? 0 : given.is_a?(String) ? given.bytesize : given.read.to_s.bytesize)
      [{ "status" => 200, "statusText" => "OK", "headers" => { "content-type" => "application/json" },
         "body" => "{}", "json" => -> { {} } }, nil]
    rescue StandardError => e
      [nil, e]
    end
    sdk = client("http://api.test", {}, { "system" => { "fetch" => fetch } })
    if T.has?("stream")
      more = sdk.binary.stream([("\0" * 4000).b], { "size" => 3000 })
      err = refused { T.handle(sdk, write)[1].put(more) }
      t.assert_equal "binary_source_refused", err.code
      t.assert_match(/more than the 3000 bytes/, err.message)

      calls.clear
      once = sdk.binary.stream([("\0" * 100).b], { "size" => 100 })
      T.handle(sdk, write)[1].put(once)
      t.assert_equal "binary_source_spent", refused { T.handle(sdk, write)[1].put(once) }.code
      t.assert_equal [100], calls
    end
    if T.has?("fs")
      file = File.join(T.tmpdir, "grows.bin")
      File.binwrite(file, ([1].pack("C") * 3000).b)
      named = sdk.binary.path(file)
      File.open(file, "ab") { |f| f.write(([2].pack("C") * 10).b) }
      err = refused { T.handle(sdk, write)[1].put(named) }
      t.assert_equal "binary_source_refused", err.code
      t.assert_match(/changed size/, err.message)
    end
  end

  def test_this_sdk_has_a_session_to_send_or_none
    skip "this SDK declares no upload session" if FOUND.empty?
    refute_empty CASES
  end

  i = 0
  FOUND.each do |ref|
    CASES.each do |name, run|
      named = name.start_with?("send() names")
      next if named == T.has?(plugin(ref))
      next if name.start_with?("send() takes the arguments") && session_args(ref).empty?
      define_method("test_session_#{i.to_s.rjust(3, '0')}_#{ref['entity']}_#{ref['dialect']}_#{name.gsub(/\W+/, '_')}") do
        @@ran += 1
        self.class.reset
        begin
          run.call(self, ref)
        rescue Minitest::Skip
          raise
        rescue StandardError, Minitest::Assertion
          @@failed += 1
          raise
        end
      end
      i += 1
    end
  end
end
