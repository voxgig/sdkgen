# ProjectName SDK codec test
#
# Every form, multipart and raw point this SDK has, driven through a real
# entity operation against a local listener that decodes what arrives. The
# cases come from the client's own config, so no case names an entity.

require "minitest/autorun"
require "socket"
require "uri"
require "json"
require_relative "../ProjectName_sdk"
require_relative "runner"

class ProjectNameCodecTest < Minitest::Test
  @@listener = nil
  @@arrivals = []
  @@answer = {}
  @@ran = 0
  @@failed = 0

  Minitest.after_run do
    puts "codec: ran #{@@ran} case(s), #{@@failed} failed"
  end

  def self.listener
    return @@listener unless @@listener.nil?
    server = TCPServer.new("127.0.0.1", 0)
    Thread.new do
      loop do
        sock = server.accept
        begin
          serve(sock)
        rescue StandardError
          nil
        ensure
          sock.close
        end
      end
    end
    @@listener = "http://127.0.0.1:#{server.addr[1]}"
  end

  def self.serve(sock)
    line = sock.gets("\r\n").to_s.strip
    method, url = line.split(" ")
    headers = {}
    while (hl = sock.gets("\r\n")) && hl != "\r\n"
      k, v = hl.split(":", 2)
      headers[k.strip.downcase] = v.to_s.strip
    end
    body = "".b
    length = headers["content-length"].to_i
    body = sock.read(length).to_s.b if length > 0
    @@arrivals << { "method" => method, "url" => url, "headers" => headers, "body" => body }
    out = (@@answer["body"] || "").b
    sock.write("HTTP/1.1 #{@@answer['status'] || 200} OK\r\n" \
      "content-type: #{@@answer['type'] || 'application/json'}\r\n" \
      "content-length: #{out.bytesize}\r\nconnection: close\r\n\r\n")
    sock.write(out)
  end

  PROBE = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false } }))
  CONFIG = ProjectNameConfig.shared_config

  # The client's entity accessors, by entity name.
  def self.accessors
    out = {}
    PROBE.public_methods(false).map(&:to_s).select { |m| m.match?(/\A[A-Z]/) }.each do |m|
      inst = begin
        PROBE.public_send(m)
      rescue StandardError
        nil
      end
      next unless inst.respond_to?(:get_name) && CONFIG["entity"].key?(inst.get_name)
      out[inst.get_name] = m
    end
    out
  end

  # Headers that state a transfer's length, coding, range or condition. A value of a
  # test's own there would spoil it, so a point that requires one goes without.
  TRANSFER_HEADERS = %w[accept-encoding content-length if-match if-none-match if-range range transfer-encoding].freeze

  # A value for each path parameter a point names, and each field its
  # selector requires.
  def self.params(point)
    out = {}
    (point["parts"] || []).each do |part|
      found = part.to_s.match(/\A\{(.+)\}\z/)
      out[found[1]] = "p1" unless found.nil?
    end
    ((point["args"] || {})["params"] || []).each do |param|
      out[param["name"]] = "p1" if param.is_a?(Hash) && param["name"].is_a?(String)
    end
    left = ((point["args"] || {})["header"] || [])
      .select { |arg| TRANSFER_HEADERS.include?((arg["orig"] || arg["name"]).to_s.downcase) }
      .map { |arg| arg["name"] }
    (((point["select"] || {})["exist"] || []) - left).each { |key| out[key] = "p1" }
    out
  end

  def self.points(ops, opname)
    ((ops[opname] || {})["points"] || []).reject { |point| point["active"] == false }
  end

  LEFT = []

  WRITES = %w[create update patch].freeze

  def self.label(ename, opname, point)
    action = (point["select"] || {})["$action"]
    "#{ename}.#{opname}#{action.nil? ? '' : ':' + action}"
  end

  # Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  # sends the body of a write and reads the answer of a load.
  def self.coded
    out = []
    CONFIG["entity"].keys.sort.each do |ename|
      ops = CONFIG["entity"][ename]["op"] || {}
      ops.keys.sort.each do |opname|
        (ops[opname]["points"] || []).each do |point|
          sends = %w[form multipart raw].include?((point["body"] || {})["kind"])
          answers = "raw" == (point["response"] || {})["kind"]
          next unless sends || answers
          out << [label(ename, opname, point),
            (sends && WRITES.include?(opname)) || (answers && "load" == opname)]
        end
      end
    end
    out
  end

  # The transfer header a call must give to reach an endpoint. The suite has no value for
  # one, so it leaves the endpoint out and says so. A call reaches its operation's only
  # endpoint, and the only one without an action, whatever it lacks.
  def self.transfer_header(ops, opname, point)
    named = (point["select"] || {})["$action"]
    return nil if points(ops, opname).count { |one| named || (one["select"] || {})["$action"].nil? } < 2
    needed = (point["select"] || {})["exist"] || []
    ((point["args"] || {})["header"] || []).select { |arg| needed.include?(arg["name"]) }
      .map { |arg| (arg["orig"] || arg["name"]).to_s }
      .find { |wire| TRANSFER_HEADERS.include?(wire.downcase) }
  end

  def self.raw_binary?(side)
    (side || {})["kind"] == "raw" && (side || {})["binary"] == true
  end

  # An entity's slots as the generator defines them: by action, the raw
  # binary load that reads it and the raw binary upload that writes it, with
  # its operation. An unnamed upload beside no unnamed load is no slot: it is
  # a session's append, or a plain operation's body.
  def self.entity_slots(ops)
    reads = {}
    writes = {}
    points(ops, "load").each do |point|
      slot = (point["select"] || {})["$action"] || ""
      reads[slot] ||= point if raw_binary?(point["response"])
    end
    %w[update patch create].each do |opname|
      points(ops, opname).each do |point|
        slot = (point["select"] || {})["$action"] || ""
        next unless raw_binary?(point["body"]) && !writes.key?(slot) && (slot != "" || reads.key?(""))
        writes[slot] = [opname, point]
      end
    end
    [reads.reject { |_, point| transfer_header(ops, "load", point) },
      writes.reject { |_, (opname, point)| transfer_header(ops, opname, point) }]
  end

  def self.slot?(table, point)
    found = table[(point["select"] || {})["$action"] || ""]
    found = found[1] if found.is_a?(Array)
    found.equal?(point)
  end

  # Whether the entity has the point's slot: one by its action, or its own file's by a plain load.
  def self.has_slot?(ops, point)
    !(point["select"] || {})["$action"].nil? ||
      points(ops, "load").any? { |load| (load["select"] || {})["$action"].nil? && raw_binary?(load["response"]) }
  end

  def self.select(point)
    action = (point["select"] || {})["$action"]
    action.nil? ? {} : { "$action" => action }
  end

  # The unnamed slot is reached with no name; an entity with no other takes none.
  def self.handle(ent, action)
    action.nil? ? ent.binary : ent.binary(action)
  end

  def self.content(name)
    ("file:" + name).b + "\x00\xFF\r\n--".b
  end

  # The data a form or multipart point is sent, and the parts it must arrive as.
  def self.plan(client, body)
    data = {}
    expect = []
    (body["fields"] || []).each do |field|
      name = field["name"]
      if true == field["binary"]
        type = body["kind"] == "form" ? nil : (field["media"] || "application/octet-stream")
        data[name] = client.binary.bytes(content(name), { "name" => "/local/dir/#{name}.bin", "type" => type })
        expect << (body["kind"] == "form" ? { "name" => name, "value" => content(name) } :
          { "name" => name, "file" => content(name),
            "filename" => name.split(%r{[\\/]}, -1).last.to_s + ".bin", "type" => type })
      elsif "deepObject" == field["style"]
        listed = true == field["list"]
        data[name] = listed ? ["a", "b c"] : { "a" => "b c", "d" => [{ "e" => ["f"] }] }
        (listed ? [["[]", "a"], ["[]", "b c"]] : [["[a]", "b c"], ["[d][0][e][]", "f"]]).each do |at, value|
          expect << { "name" => name + at, "value" => value.b }
        end
      elsif true == field["list"]
        data[name] = ["a", "b c"]
        expect << { "name" => name, "value" => "a".b } << { "name" => name, "value" => "b c".b }
      elsif field["join"].is_a?(String)
        data[name] = ["a", "b"]
        expect << { "name" => name, "value" => ("a" + field["join"] + "b").b }
      else
        data[name] = "v\"#{name}\r\n"
        expect << { "name" => name, "value" => "v\"#{name}\r\n".b }
      end
    end
    [data, expect]
  end

  def self.multipart(arrived)
    type = arrived["headers"]["content-type"].to_s
    boundary = type[/boundary=([^;]+)/, 1]
    raise "no boundary in #{type}" if boundary.nil?
    text = arrived["body"]
    raise "the body does not close" unless text.end_with?("--#{boundary}--\r\n".b)
    text.split("--#{boundary}".b)[1..-2].map do |chunk|
      at = chunk.index("\r\n\r\n".b)
      head = chunk[2...at]
      body = chunk[(at + 4)..-3]
      disp = head.match(/^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?\r?$/)
      raise "a part without a disposition: #{head.inspect}" if disp.nil?
      ctype = head[/^Content-Type: (.*?)\r?$/, 1]
      disp[2].nil? ? { "name" => disp[1], "value" => body } :
        { "name" => disp[1], "file" => body, "filename" => disp[2], "type" => ctype }
    end
  end

  # An upload session entity: its raw append is its driver's, not a slot.
  def self.session?(accessor)
    PROBE.public_send(accessor).respond_to?(:resume)
  end

  def self.cases
    out = []
    acc = accessors

    CONFIG["entity"].keys.sort.each do |ename|
      accessor = acc[ename]
      next if accessor.nil?
      ops = CONFIG["entity"][ename]["op"] || {}
      _, slot_writes = entity_slots(ops)

      ops.keys.sort.each do |opname|
        (ops[opname]["points"] || []).each do |point|
          action = (point["select"] || {})["$action"]
          label = label(ename, opname, point)
          rb = point["body"] || {}
          rs = point["response"] || {}
          writes = WRITES.include?(opname)

          header = transfer_header(ops, opname, point)
          unless header.nil?
            if %w[form multipart raw].include?(rb["kind"]) || rs["kind"] == "raw"
              LEFT << label
              puts "codec: #{label} left out, its endpoint requires #{header}"
            end
            next
          end

          if %w[form multipart].include?(rb["kind"]) && writes
            out << ["#{label} sends a #{rb['kind']} body", lambda do |t, client|
              data, expect = plan(client, rb)
              @@answer = { "body" => JSON.generate({ "id" => "p1" }) }
              client.public_send(accessor).public_send(opname, params(point).merge(select(point)).merge(data))
              arrived = t.arrived
              names = expect.map { |e| e["name"] }
              if rb["kind"] == "form"
                t.assert_equal rb["media"], arrived["headers"]["content-type"]
                got = URI.decode_www_form(arrived["body"], Encoding::BINARY)
                  .map { |n, v| { "name" => n.dup.force_encoding("UTF-8"), "value" => v } }
                t.assert_equal expect, got.select { |g| names.include?(g["name"]) }
              else
                t.assert_equal expect, multipart(arrived).select { |g| names.include?(g["name"]) }
              end
            end]
          end

          if rb["kind"] == "raw" && writes && !session?(accessor)
            out << ["#{label} sends a raw #{true == rb['binary'] ? 'binary' : 'text'} body", lambda do |t, client|
              @@answer = { "body" => JSON.generate({ "id" => "p1" }) }
              ent = client.public_send(accessor)
              ent.data_set(params(point))
              ent.match_set(params(point))
              if true == rb["binary"] && !slot?(slot_writes, point)
                ent.public_send(opname, params(point).merge(select(point))
                  .merge("$body" => client.binary.bytes(content(label), { "type" => rb["media"] })))
                t.assert_equal content(label), t.arrived["body"]
              elsif true == rb["binary"]
                got = handle(ent, action).put(client.binary.bytes(content(label), { "type" => rb["media"] }))
                t.assert_same ent, got
                t.assert_equal content(label), t.arrived["body"]
              else
                ent.public_send(opname, select(point).merge("$body" => "text \"#{label}\"\n"))
                t.assert_equal "text \"#{label}\"\n".b, t.arrived["body"]
              end
              t.assert_equal rb["media"], t.arrived["headers"]["content-type"]
            end]
          end

          if rb["kind"] == "raw" && writes
            out << ["#{label} refuses a bare stream past limit.buffer, read no further", lambda do |t, _client|
              small = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => listener, "auth" => { "active" => false },
                                                                        "limit" => { "buffer" => 1024 } }))
              pulled = 0
              stream = Enumerator.new { |y| 64.times { pulled += 1; y << ("\0" * 512).b } }
              ent = small.public_send(accessor)
              ent.data_set(params(point))
              ent.match_set(params(point))
              refused = begin
                ent.public_send(opname, params(point).merge(select(point)).merge("$body" => stream))
                nil
              rescue ProjectNameError => e
                e
              end
              t.assert_equal "binary_too_large", refused&.code
              t.assert_includes refused.message, "client.binary.stream("
              t.assert pulled <= 4, "the stream was read on to chunk #{pulled}"
              t.assert_empty @@arrivals, "the body was sent"

              @@answer = { "body" => JSON.generate({ "id" => "p1" }) }
              ent.public_send(opname, params(point).merge(select(point))
                .merge("$body" => Enumerator.new { |y| y << ("\0" * 1024).b }))
              t.assert_equal 1024, t.arrived["body"].bytesize
            end]
          end

          if rs["kind"] == "raw" && opname == "load"
            out << ["#{label} reads a raw #{true == rs['binary'] ? 'binary' : 'text'} body", lambda do |t, client|
              ent = client.public_send(accessor)
              ent.data_set(params(point))
              ent.match_set(params(point))
              if true == rs["binary"]
                @@answer = { "type" => rs["media"], "body" => content(label) }
                t.assert_equal content(label), handle(ent, action).bytes
                refused = begin
                  ent.load(params(point).merge(select(point)))
                  nil
                rescue ProjectNameError => e
                  e
                end
                t.assert_equal "binary_sink_required", refused&.code
              else
                @@answer = { "type" => rs["media"], "body" => "café #{label}" }
                explain = {}
                t.assert_same ent, ent.load(params(point).merge(select(point)), { "explain" => explain })
                t.assert_equal "café #{label}", ent.data_get["$body"]
                t.assert_equal "café #{label}", explain["result"]["text"]
              end
            end]
          end
        end
      end
    end
    out + store_cases(acc)
  end

  # The slots of an entity that answer bytes, by name, and the write points of
  # any binary field, so the test feature's byte store is driven offline.
  def self.store_cases(acc)
    out = []
    CONFIG["entity"].keys.sort.each do |ename|
      accessor = acc[ename]
      next if accessor.nil?
      ops = CONFIG["entity"][ename]["op"] || {}
      reads, writes = entity_slots(ops)

      unless reads.empty?
        out << ["#{ename}: data() refuses a binary source, and keeps the record it had", lambda do |t, client|
          ent = client.public_send(accessor)
          ent.data_set({ "title" => "kept" })
          refused = begin
            ent.data_set({ "title" => "lost", "meta" => { "file" => client.binary.bytes("x") } })
            nil
          rescue ProjectNameError => e
            e
          end
          t.assert_equal "binary_source_refused", refused&.code
          t.assert_includes refused.message, "meta.file"
          t.assert_equal({ "title" => "kept" }, ent.data_get)
        end]
      end

      offline = lambda do |point, extra = {}|
        id = params(point)
        client = ProjectNameSDK.test({ "entity" => { ename => { "p1" => id } } }.merge(extra))
        ent = client.public_send(accessor)
        ent.data_set(id)
        ent.match_set(id)
        [client, ent]
      end

      reads.each do |slot, point|
        out << ["#{ename}: slot \"#{slot}\" never written answers 404, and a seeded one its bytes", lambda do |t, _client|
          _, ent = offline.call(point)
          missing = begin
            handle(ent, slot.empty? ? nil : slot).bytes
            nil
          rescue ProjectNameError => e
            e
          end
          t.assert_equal 404, missing&.status
          _, seeded = offline.call(point, { "binary" => { ename => { "p1" => {
            (slot.empty? ? "$body" : slot) => { "data" => ("seed\0" + slot).bytes, "type" => point["response"]["media"] } } } } })
          t.assert_equal ("seed\0" + slot).b, handle(seeded, slot.empty? ? nil : slot).bytes
        end]
      end

      # A raw binary body that is no slot is the operation's own: in test mode
      # it answers as declared, a record or text, and no bytes are kept.
      %w[create update patch].each do |opname|
        points(ops, opname).each do |point|
          next if !raw_binary?(point["body"]) || has_slot?(ops, point) || session?(accessor) ||
            transfer_header(ops, opname, point)
          out << ["#{ename}.#{opname}: a plain raw binary body answers a record offline", lambda do |t, _client|
            client = ProjectNameSDK.test({ "entity" => { ename => { "p1" => params(point) } } })
            ent = client.public_send(accessor)
            unless opname == "create"
              ent.data_set(params(point))
              ent.match_set(params(point))
            end
            got = ent.public_send(opname, params(point).merge(select(point))
              .merge("$body" => client.binary.bytes(content("plain #{opname}"), { "type" => point["body"]["media"] })))
            t.assert_same ent, got
            record = ent.data_get
            t.assert_kind_of Hash, record
            t.refute_nil record["id"], record.inspect unless "raw" == (point["response"] || {})["kind"]
            t.refute_includes JSON.generate(record), "plain "
            t.assert_equal({}, client.features.find { |f| f.get_name == "test" }.slots[ename] || {})
          end]
        end
      end

      ["create", "update", "patch"].each do |opname|
        ((ops[opname] || {})["points"] || []).each do |point|
          rb = point["body"] || {}
          slot = (point["select"] || {})["$action"] || ""
          if reads.key?(slot) && slot?(writes, point)
            out << ["#{ename}.#{opname}: slot \"#{slot}\" round-trips offline, outside the record", lambda do |t, _client|
              client, ent = offline.call(point)
              ent.match_set(params(reads[slot]).merge(params(point)))
              bytes = content("offline #{slot}")
              got = handle(ent, slot.empty? ? nil : slot).put(client.binary.bytes(bytes, { "type" => rb["media"] }))
              t.assert_same ent, got
              t.assert_equal bytes, handle(ent, slot.empty? ? nil : slot).bytes
              t.refute_includes JSON.generate(ent.data_get), "offline", "the bytes reached the record"
              store = client.features.find { |f| f.get_name == "test" }.slots
              t.assert_equal ["etag", "size", "type"], store[ename]["p1"][slot].keys.sort
              t.assert_equal bytes.bytesize, store[ename]["p1"][slot]["size"]
            end]
          end
          next unless rb["kind"] == "multipart" && opname == "create" && transfer_header(ops, opname, point).nil?
          (rb["fields"] || []).select { |f| f["binary"] == true }.each do |field|
            next unless reads.key?(field["name"])
            out << ["#{ename}.create: multipart field \"#{field['name']}\" fills its slot offline", lambda do |t, _client|
              client = ProjectNameSDK.test({ "entity" => { ename => {} } })
              bytes = content("part #{field['name']}")
              ent = client.public_send(accessor)
              ent.create(params(point).merge(select(point))
                .merge(field["name"] => client.binary.bytes(bytes, { "type" => field["media"] })))
              t.refute_includes JSON.generate(ent.data_get), "part ", "the bytes reached the record"
              made = ent.data_get
              ent.match_set(params(reads[field["name"]]).keys.to_h { |name| [name, made[name] || made["id"]] })
              t.assert_equal bytes, ent.binary(field["name"]).bytes
            end]
          end
        end
      end
    end
    out
  end

  CASES = cases

  def arrived
    refute_empty @@arrivals, "nothing arrived"
    @@arrivals.last
  end

  def test_this_sdk_has_a_point_to_drive
    coded = self.class.coded
    refute_empty coded, "no form, multipart or raw point was found"
    missed = coded.select do |label, driven|
      driven && !LEFT.include?(label) && CASES.none? { |name, _| name.start_with?(label + " ") }
    end
    assert_empty missed.map(&:first), "no case drives these"
    return if coded.any? { |_, driven| driven }
    skip("the suite sends what a write sends and reads what a load reads, so it drives none of " +
      coded.map(&:first).join(", "))
  end

  CASES.each_with_index do |(name, run), i|
    define_method("test_codec_#{i.to_s.rjust(3, '0')}_#{name.gsub(/\W+/, '_')}") do
      @@ran += 1
      @@arrivals.clear
      @@answer = {}
      begin
        run.call(self, ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => self.class.listener, "auth" => { "active" => false } })))
      rescue StandardError, Minitest::Assertion
        @@failed += 1
        raise
      end
    end
  end
end


# A slot's transfer and other origins, through the client's own handle: the
# API redirects, a second origin records what reaches it. A download follows
# bare of every credential, an upload is refused, and the Location's query
# never reaches a diagnostic.
class ProjectNameCodecOriginsTest < Minitest::Test
  SECRET = "ORIGIN-SECRET-w2e3r4t5"
  CAPABILITY = "CAPSIG-q1w2e3r4t5"
  C = ProjectNameCodecTest

  @@tally = { "refused" => 0, "followed" => 0, "leaked" => 0 }
  @@arrived = []
  @@bases = nil

  Minitest.after_run do
    puts "binary: origins refused #{@@tally['refused']} redirect(s), followed " \
      "#{@@tally['followed']}, leaked #{@@tally['leaked']} credential(s)"
  end

  def self.bases
    return @@bases unless @@bases.nil?
    api = TCPServer.new("127.0.0.1", 0)
    other = TCPServer.new("127.0.0.1", 0)
    otherbase = "http://localhost:#{other.addr[1]}"
    serve = lambda do |server, where|
      Thread.new do
        loop do
          sock = server.accept
          begin
            method, url = sock.gets("\r\n").to_s.split(" ")
            headers = {}
            while (line = sock.gets("\r\n")) && line != "\r\n"
              k, v = line.split(":", 2)
              headers[k.strip.downcase] = v.to_s.strip
            end
            length = headers["content-length"].to_i
            sock.read(length) if length > 0
            @@arrived << { "where" => where, "method" => method, "url" => url.to_s, "headers" => headers }
            if where == "other"
              body = method == "GET" ? "FAR-BYTES" : "{}"
              sock.write("HTTP/1.1 200 OK\r\ncontent-type: #{headers['x-want'] || 'application/octet-stream'}\r\n" \
                "content-length: #{body.bytesize}\r\nconnection: close\r\n\r\n#{body}")
            else
              sock.write("HTTP/1.1 #{method == 'GET' ? 302 : 307} Found\r\nlocation: #{otherbase}/far?sig=#{CAPABILITY}\r\n" \
                "content-length: 0\r\nconnection: close\r\n\r\n")
            end
          rescue StandardError
            nil
          ensure
            sock.close
          end
        end
      end
    end
    serve.call(api, "api")
    serve.call(other, "other")
    @@bases = "http://127.0.0.1:#{api.addr[1]}"
  end

  def self.slots
    acc = C.accessors
    out = []
    C::CONFIG["entity"].keys.sort.each do |ename|
      next if acc[ename].nil? || C.session?(acc[ename])
      ops = C::CONFIG["entity"][ename]["op"] || {}
      reads, writes = C.entity_slots(ops)
      ["load", "update", "patch", "create"].each do |opname|
        C.points(ops, opname).each do |point|
          read = opname == "load" && C.slot?(reads, point)
          write = opname != "load" && C.slot?(writes, point)
          next unless read || write
          out << { "accessor" => acc[ename], "slot" => (point["select"] || {})["$action"] || "", "point" => point,
            "way" => read ? "read" : "write" }
        end
      end
    end
    out
  end

  SLOTS = slots

  # The credential where a listener may see it: where this API's own auth puts
  # it (a header, a Basic pair, a cookie, the query), or in the header these
  # cases set, which is all an API declaring no auth carries.
  def carries(a)
    return true if JSON.generate(a["headers"]).include?(SECRET) || a["url"].include?(SECRET)
    basic = /\Abasic\s+(\S+)/i.match(a["headers"]["authorization"].to_s)
    !basic.nil? && basic[1].unpack1("m").include?(SECRET.b)
  end

  def bare
    assert @@arrived.any? { |a| a["where"] == "api" && carries(a) },
      "the API itself was not sent the credential"
    @@arrived.select { |a| a["where"] == "other" }.each do |a|
      @@tally["leaked"] += 1 if carries(a)
    end
    assert_equal 0, @@tally["leaked"], "a credential reached another origin"
  end

  if SLOTS.empty?
    puts "binary: origins skipped, this SDK declares no binary slot"
  else
    lack = [["read", "no read slot to follow"], ["write", "no write slot to refuse"]]
      .reject { |way, _| SLOTS.any? { |s| s["way"] == way } }.map { |_, why| why }
    puts "binary: origins has #{lack.join(' and ')}" unless lack.empty?
  end

  def test_this_sdk_has_a_slot_to_send_to_another_origin
    skip "this SDK declares no binary slot" if SLOTS.empty?
    refute_empty SLOTS, "no binary slot was found"
  end

  SLOTS.each_with_index do |s, i|
    name = "test_origins_#{i}_#{s['accessor']}_#{s['slot']}_#{s['way'] == 'read' ? 'download_follows_bare' : 'upload_refused'}"
    define_method(name) do
      @@arrived.clear
      want = s["way"] == "read" ? s["point"]["response"]["media"] : "application/json"
      given = { "base" => self.class.bases, "clean" => { "values" => [SECRET] },
                "headers" => { "authorization" => "Bearer #{SECRET}", "x-want" => want } }
      client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(ProjectNameTestRunner.signed(
        given.merge(ProjectNameTestRunner.credential(SECRET, SECRET)))))
      ent = client.public_send(s["accessor"])
      ent.data_set(C.params(s["point"]))
      ent.match_set(C.params(s["point"]))
      h = C.handle(ent, s["slot"].empty? ? nil : s["slot"])
      explain = {}
      if s["way"] == "read"
        assert_equal "FAR-BYTES", h.bytes(nil, { "explain" => explain })
        assert_equal ["api", "other"], @@arrived.map { |a| a["where"] }
        bare
        @@tally["followed"] += 1
      else
        refused = begin
          h.put(client.binary.bytes("UP", { "type" => s["point"]["body"]["media"] }), nil, { "explain" => explain })
          nil
        rescue ProjectNameError => e
          e
        end
        assert_equal "binary_redirect_refused", refused&.code
        assert_equal ["api"], @@arrived.map { |a| a["where"] }
        refute_nil explain["fetchdef"], "the explain record is empty"
        refute_nil explain["err"], "the explain record is empty"
        text = JSON.generate({ "refused" => refused.to_h, "message" => refused.message, "explain" => client.get_utility.clean.call(client.get_root_ctx, explain) })
        refute_includes text, CAPABILITY, "the Location reached a diagnostic"
        @@tally["refused"] += 1
      end
    end
  end
end


# The core read of a slot, with the binary feature off: the same type,
# identity and length rules as the feature's, by the same functions.
class ProjectNameCodecCoreReadTest < Minitest::Test
  C = ProjectNameCodecTest
  FILE = ("CORE-" + "c" * 95).b

  READS = C.accessors.keys.sort.flat_map do |ename|
    accessor = C.accessors[ename]
    next [] if C.session?(accessor)
    ops = C::CONFIG["entity"][ename]["op"] || {}
    C.points(ops, "load").select { |p| C.raw_binary?(p["response"]) && C.transfer_header(ops, "load", p).nil? }
      .map { |p| { "accessor" => accessor, "point" => p } }
  end
  READ = READS.first

  def core(status, headers, body)
    sent = []
    fetch = lambda do |_url, fetchdef|
      sent << fetchdef["headers"]
      res = { "status" => status, "statusText" => "OK", "headers" => headers }
      res[body.is_a?(String) ? "body" : "stream"] = body
      [res, nil]
    end
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://api.test", "auth" => { "active" => false },
                                                               "system" => { "fetch" => fetch } }))
    ent = client.public_send(READ["accessor"])
    ent.data_set(C.params(READ["point"]))
    ent.match_set(C.params(READ["point"]))
    [sent, C.handle(ent, (READ["point"]["select"] || {})["$action"])]
  end

  def refusal
    yield
    raise "expected a refusal"
  rescue ProjectNameError => e
    e
  end

  def test_h31_the_core_read_refuses_a_coded_answer_another_type_and_a_short_body
    skip "this SDK has no binary read" if READ.nil?
    media = READ["point"]["response"]["media"].to_s
    typed = { "content-type" => media, "content-length" => FILE.bytesize.to_s }

    sent, whole = core(200, typed.merge("content-encoding" => "identity, IDENTITY"), FILE)
    assert_equal FILE, whole.bytes
    asked = (sent[0] || {}).select { |k, _| k.to_s.downcase == "accept-encoding" }.values
    assert_equal ["identity"], asked

    coded = refusal { core(200, typed.merge("content-encoding" => "gzip"), FILE)[1].bytes }
    assert_equal "binary_type_unexpected", coded.code, coded.message
    assert_includes coded.message, "content-encoding gzip"

    other = refusal { core(200, { "content-type" => "text/html" }, "<b>x")[1].bytes }
    assert_equal "binary_type_unexpected", other.code, other.message

    short = refusal { core(200, typed.merge("content-length" => "200"), FILE)[1].bytes }
    assert_equal "binary_truncated", short.code, short.message
    assert_includes short.message, "100 of the 200 bytes"

    broken = Enumerator.new do |y|
      y << FILE.byteslice(0, 40)
      raise IOError, "socket hang up"
    end
    failed = refusal { core(200, typed, broken)[1].bytes }
    assert_equal "binary_truncated", failed.code, failed.message
    refute_includes failed.message, "socket hang up"

    notmodified = refusal { core(304, typed, nil)[1].bytes }
    assert_equal "request_status", notmodified.code
    assert_equal 304, notmodified.status
  end
end
