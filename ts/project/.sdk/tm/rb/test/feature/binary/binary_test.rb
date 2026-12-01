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
require "zlib"
require "stringio"
require "tmpdir"
require "fileutils"
require_relative "../../../ProjectName_sdk"

class ProjectNameBinaryTest < Minitest::Test
  ETAG = '"v1"'
  SIZE = 70000

  @@ran = 0
  @@failed = 0

  Minitest.after_run do
    if NOSLOT
      puts "binary: skipped, this SDK declares no binary slot"
    else
      puts "binary: ran #{@@ran} case(s), #{@@failed} failed"
    end
  end

  PROBE = ProjectNameSDK.new({ "base" => "http://127.0.0.1:1" })
  CONFIG = ProjectNameConfig.shared_config
  # The plugins this SDK was generated with, as the active feature holds them.
  PLUGINS = ProjectNameSDK.new({ "base" => "http://127.0.0.1:1",
    "feature" => { "binary" => { "active" => true } } })._binary.plugins.keys.sort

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

  def self.params(point)
    out = {}
    (point["parts"] || []).each do |part|
      m = part.to_s.match(/\A\{(.+)\}\z/)
      out[m[1]] = "p1" unless m.nil?
    end
    out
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

  # The slots: an action's (or the entity's own) raw binary load, and its raw
  # binary upload by update, patch or create.
  def self.slots
    acc = accessors
    out = { "read" => [], "write" => [], "multipart" => [] }
    CONFIG["entity"].keys.sort.each do |ename|
      accessor = acc[ename]
      next if accessor.nil?
      ops = CONFIG["entity"][ename]["op"] || {}
      ops.keys.sort.each do |opname|
        (ops[opname]["points"] || []).each do |point|
          slot = (point["select"] || {})["$action"] || ""
          one = { "entity" => ename, "accessor" => accessor, "slot" => slot, "op" => opname, "point" => point }
          res = point["response"] || {}
          body = point["body"] || {}
          out["read"] << one if opname == "load" && res["kind"] == "raw" && res["binary"] == true
          if %w[update patch create].include?(opname) && body["kind"] == "raw" && body["binary"] == true &&
              out["write"].none? { |w| w["entity"] == ename && w["slot"] == slot }
            out["write"] << one
          end
          if %w[create update patch].include?(opname) && body["kind"] == "multipart" &&
              (body["fields"] || []).any? { |f| f["binary"] == true }
            out["multipart"] << one
          end
        end
      end
    end
    out
  end

  def self.client(opts = {}, sdkopts = {})
    ProjectNameSDK.new({ "base" => NET.base }.merge(sdkopts)
      .merge("feature" => { "binary" => { "active" => true }.merge(opts) }))
  end

  def self.handle(sdk, slot)
    ent = sdk.public_send(slot["accessor"])
    ent.data_set(params(slot["point"]))
    ent.match_set(params(slot["point"]))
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

  def self.tmpdir
    Dir.mktmpdir("binary-test-")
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

    add.call("past maxBuffer is refused in memory", lambda do |t|
      _, h = handle(client({}, { "maxBuffer" => 100 }), slot)
      t.assert_equal "binary_too_large", refused { h.bytes }.code
    end)

    add.call("past maxBuffer with no declared length is refused as it arrives", lambda do |t|
      NET.fault = "chunked"
      _, h = handle(client({}, { "maxBuffer" => 100 }), slot)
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

    add.call("requireDigest refuses a file with no digest", lambda do |t|
      NET.fault = "nodigest"
      _, h = handle(client({ "requireDigest" => true }), slot)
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

      add.call("an undeclared length past maxBytes fails, and leaves no partial file", lambda do |t|
        NET.fault = "chunked"
        dir = tmpdir
        _, h = handle(client({ "maxBytes" => 100 }), slot)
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
    select = slot["slot"].empty? ? {} : { "$action" => slot["slot"] }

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
        ent.public_send(slot["op"], params(slot["point"]).merge(select).merge("$body" => sdk.binary.bytes(content)))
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

      add.call("a streamed upload is marked a transfer, with no reopen", lambda do |t|
        defs = []
        sdk = client({}, { "system" => { "fetch" => recording(defs) } })
        _, h = handle(sdk, slot)
        h.put(sdk.binary.stream([content]))
        t.assert_equal "write", defs[0]["transfer"]["direction"]
        t.assert_equal slot["slot"], defs[0]["transfer"]["slot"]
        t.assert_nil defs[0]["reopen"]
      end)

      add.call("a stream source past maxBuffer still moves, unbuffered", lambda do |t|
        sdk = client({}, { "maxBuffer" => 1024 })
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
        t.refute_nil err, "the upload succeeded"
        t.assert_includes err.message, "the source broke mid-send"
        # The listener records the cut request late; a later case must not see it.
        deadline = Time.now + 5
        sleep 0.01 while NET.arrivals.empty? && Time.now < deadline
        NET.arrivals.clear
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
    return [] unless has?("fs") || has?("stream")
    field = slot["point"]["body"]["fields"].find { |f| f["binary"] == true }
    content = "part\x00\xFF".b + label.b
    [["#{label}: a multipart body streams its file part", lambda do |t|
      sdk = client
      src = if has?("fs")
              file = File.join(tmpdir, "part.bin")
              File.binwrite(file, content)
              sdk.binary.path(file, { "type" => "application/octet-stream" })
            else
              sdk.binary.stream([content], { "name" => "part.bin" })
            end
      select = action.nil? ? {} : { "$action" => action }
      sdk.public_send(slot["accessor"]).public_send(slot["op"],
        params(slot["point"]).merge(select).merge(field["name"] => src))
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
    puts "binary: store ran #{@@ran} case(s), #{@@failed} failed" unless T::NOSLOT
  end

  def self.seeded(slot)
    (0...STORE).map { |i| (i * 13 + slot["slot"].length) & 255 }.pack("C*")
  end

  # A test client whose slot holds the seed, served as the point declares.
  def self.offline(slot, extra = {})
    media = (slot["point"]["response"] || {})["media"] || (slot["point"]["body"] || {})["media"] ||
      "application/octet-stream"
    ProjectNameSDK.test({
      "entity" => { slot["entity"] => { "p1" => T.params(slot["point"]) } },
      "binary" => { slot["entity"] => { "p1" => { (slot["slot"].empty? ? "$body" : slot["slot"]) =>
        { "data" => seeded(slot).bytes, "type" => media }.merge(extra) } } },
    }, { "feature" => { "binary" => { "active" => true } } })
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
      add.call(slot, "put() stores what bytes() then reads, under its conditions", lambda do |t|
        sdk = offline(read)
        _, h = T.handle(sdk, slot)
        h.bytes
        before = h.info["etag"]
        t.assert_equal 412, T.refused { h.put(sdk.binary.bytes(content), { "ifMatch" => '"other"' }) }.status
        t.assert_equal 412, T.refused { h.put(sdk.binary.bytes(content), { "ifNoneMatch" => "*" }) }.status
        h.put(sdk.binary.bytes(content), { "ifMatch" => before })
        t.refute_equal before, h.info["etag"], "the stored version did not change"
        t.assert_equal content, h.bytes
      end)
      if T.has?("digest")
        add.call(slot, "put() with a digest is checked by the store", lambda do |t|
          sdk = offline(read)
          _, h = T.handle(sdk, slot)
          h.put(sdk.binary.bytes(content), { "digest" => "sha-256" })
          t.assert_equal content, h.bytes
        end)
      end
      if T.has?("stream")
        add.call(slot, "put() of a stream source stores it whole", lambda do |t|
          sdk = offline(read)
          _, h = T.handle(sdk, slot)
          h.put(sdk.binary.stream([content.byteslice(0, 3), content.byteslice(3..)]))
          t.assert_equal content, h.bytes
        end)
      end
    end
    out
  end

  CASES = cases

  def test_this_sdk_has_a_slot_to_store
    skip "this SDK declares no binary slot" if T::NOSLOT
    refute_empty CASES, "no binary slot was found"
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
