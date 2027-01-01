# ProjectName SDK binary feature: what the runners of its shared cases have in common
#
# A case is a conversation: calls, and for each the requests that it sends, with
# their answers.
require "json"
require "minitest/autorun"
require "time"
require "timeout"
require "uri"
require_relative "binary_support"
require_relative "../../omni"

module ProjectNameBinaryCorpus
  H = ProjectNameBinarySupport
  Runner = ProjectNameTestRunner

  ORIGIN = {
    "api" => "https://api.example.test", "far" => "https://files.example.test",
    "other" => "https://other.example.test",
  }.freeze

  TRANSPORT_HEADERS = %w[accept accept-encoding connection content-length host user-agent].freeze

  # The client's own secrets, and what the signature of every link begins with.
  COOKIE = "sid-w5Nc8Jd2"
  OWN = [H::SECRETS[0], H::SECRETS[1], H::BASIC, COOKIE].freeze
  STEM = H.signature("").freeze

  BLOCK = Array.new(65536) { |i| (i * 7 + (i >> 8)) & 255 }.pack("C*").freeze

  TIME_AS = {
    "iso" => ->(at) { Time.at(at).utc.iso8601(3) },
    "seconds" => ->(at) { at },
    "millis" => ->(at) { at * 1000 },
    "local" => ->(at) { Time.at(at).utc.strftime("%Y-%m-%dT%H:%M:%S") },
    "offset" => ->(at) { Time.at(at + 7200).utc.strftime("%Y-%m-%dT%H:%M:%S+02:00") },
    "http" => ->(at) { Time.at(at).httpdate },
  }.freeze

  Got = Struct.new(:url, :method, :headers, :body)

  # A case with each word replaced, as `#SIG1` by the signature of the first link, and
  # `{ "in" => 60 }` by a time so many seconds from `now`.
  def self.filled_in(node, now, words)
    case node
    when String
      node.gsub(/#([A-Z]+)(\d?)/) { $1 == "SIG" ? H.signature($2) : words[$1 + $2] || words[$1] || $& }
    when Array
      node.map { |one| filled_in(one, now, words) }
    when Hash
      return TIME_AS[node["as"] || "iso"].call(now + node["in"]) unless node["in"].nil?
      node.to_h { |name, value| [filled_in(name, now, words), filled_in(value, now, words)] }
    else
      node
    end
  end

  # How a value differs from what a case says of it, if anything: a map names only
  # what the case is about, null is nothing, and `#ANY` is anything else.
  def self.differs(got, want, at)
    if want.is_a?(Hash) || want.is_a?(Array)
      pairs = want.is_a?(Hash) ? want.to_a : want.each_with_index.map { |value, i| [i, value] }
      return pairs.flat_map do |name, value|
        held = (got.is_a?(Hash) && name.is_a?(String)) || (got.is_a?(Array) && name.is_a?(Integer)) ? got[name] : nil
        differs(held, value, "#{at}.#{name}")
      end
    end
    return [] if want == "#ANY" ? !got.nil? : got == want
    ["#{at} is #{got.inspect}, not #{want.inspect}"]
  end

  # A map with what a case states in place of its members, deep within it, where null
  # takes one out.
  def self.changed(held, given)
    return given unless given.is_a?(Hash)
    own = held.is_a?(Hash) ? held.dup : {}
    given.each do |name, value|
      own[name] = changed(own[name], value)
      own.delete(name) if own[name].nil?
    end
    own
  end

  # The words that a text does not have in their order, and those it is to lack.
  def self.misses(text, want, at)
    text = text.b
    from = 0
    lost = (want["has"] || []).reject do |word|
      found = text.index(word.b, from)
      from = [from, found + word.bytesize].max unless found.nil?
      found
    end
    lost.map { |word| "#{at} lacks #{word}" } +
      (want["lacks"] || []).select { |word| text.include?(word.b) }.map { |word| "#{at} has #{word}" }
  end

  # The answer of an endpoint that has this for its record, where the model takes it from.
  def self.recorded(point, record, headers = {})
    json = {}
    H.place(json, (point["transform"] || {})["res"].to_s[/\A`(body.*)`\z/, 1] || "body", record)
    { "headers" => { "content-type" => "application/json" }.merge(headers), "body" => { "json" => json["body"] } }
  end

  # The first plugin, feature or option of a case that this SDK does not have.
  def self.lacks_of(kase, plugins)
    clients = [kase] + kase["steps"].map { |step| step["client"] || {} }
    features = clients.flat_map { |one| one["feature"] || [] }.map { |one| one["name"] }
    ids = clients.flat_map { |one| (one["options"] || {}).keys }
    (plugins + (kase["plugin"] || [])).find { |name| !H.has?(name) } || features.find { |name| !H.featured?(name) } ||
      ids.find { |id| !(ProjectNameUtilities::OPTION[id] || {})["retired"].nil? }
  end

  # One case as it runs. What one kind of case says for itself is a class of its own:
  # the entity that a new client's calls are made on (`start`), what a mock holds in test
  # mode (`mocked`), a step's call, the token that it leaves and how its `outcome` differs,
  # and each request held against the one expected (`check`) and answered (`reply`).
  class World
    attr_reader :kase, :found, :client

    def initialize(kase)
      @kase = kase
      # What of the client's own the API was sent first, as it is then to be each time.
      @own = nil
      # A client of this case holds no credential.
      @open = false
      # What a step has yet to send, and the number of the step and of its request.
      @wire = []
      @at = [0, 0]
      @lines = []
      @found = []
    end

    # Runs the steps. What is wrong with the case: a control must have a finding of
    # its own, and no other case has any.
    def run
      control = @kase["control"]
      @kase["steps"].each { |step| run_step(step) }
      other = @found.reject { |what| what.start_with?("#{control}: ") }
      return other if control.nil? || other.length < @found.length
      ["the check that it is a control of found nothing"]
    end

    protected

    # Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
    # `from` where and how many, else to the file's end.
    def bytes_of(body)
      return body.to_s.b if body.nil? || body.is_a?(String)
      return (" " * body["pad"].to_i + JSON.generate(body["json"])).b if body.key?("json")
      from = body["from"] || 0
      stop = body["size"].nil? ? @kase["file"]["size"] : from + body["size"]
      (BLOCK * ((stop + BLOCK.bytesize - 1) / BLOCK.bytesize)).byteslice(from, stop - from) || "".b
    end

    def note(kind, what)
      @found << "#{kind}: step #{@at[0]} request #{@at[1]}: #{what}"
    end

    private

    # Holds what a request carries against the case. A bare one has nothing of the client's,
    # and no header that neither the case names nor a transport adds.
    def check_carried(want, got, bare)
      wrong = ->(what) { note("wire", what) }
      stated = want["headers"] || {}
      ProjectNameBinaryCorpus.differs(got.headers, stated, "its header").each(&wrong)
      length = got.body.bytesize.to_s
      ProjectNameBinaryCorpus.differs(got.headers["content-length"] || length, length, "its length").each(&wrong)
      all = [got.url.b, JSON.generate(got.headers).b, got.body].join("\n".b)
      ProjectNameBinaryCorpus.misses(all, want, "it").each(&wrong)
      unless bare
        own = [H::CANARY, *OWN].select { |secret| all.include?(secret) }.join(",")
        @own ||= own
        ProjectNameBinaryCorpus.differs(got.headers, { "x-canary" => H::CANARY }, "its header").each(&wrong)
        ProjectNameBinaryCorpus.differs(own, @own, "what it has of the client").each(&wrong)
        return
      end
      (got.headers.keys - TRANSPORT_HEADERS - stated.keys)
        .each { |name| note("bare", "it has a header that no one stated: #{name}") }
      ProjectNameBinaryCorpus.misses(all, { "lacks" => [*OWN, H::CANARY] }, "it").each { |what| note("bare", what) }
    end

    # A fault of the runner's own, which an SDK would take for a lost request.
    def sure
      yield
    rescue StandardError => e
      note("wire", "the runner failed: #{e.message}")
      raise
    end

    # The transport of a case: holds each request against the next one expected, and answers it.
    def answer(url, fetchdef)
      @at[1] += 1
      expected = @wire.shift || {}
      want, res = expected.values_at("req", "res")
      res ||= {}
      headers = (fetchdef["headers"] || {}).to_h { |name, value| [name.to_s.downcase, value.to_s] }
      body = fetchdef["body"]
      body = body.read if body.respond_to?(:read)
      got = Got.new(url.to_s, (fetchdef["method"] || "GET").to_s.upcase, headers, body.to_s.b)
      headers["x-added"] = H::CANARY if @kase["control"] == "bare"
      if want.nil?
        note("wire", "it is one more than the case has: #{got.method} #{got.url}")
        return nil, RuntimeError.new("the case answers no such request")
      end
      sure { check_carried(want, got, check(want, got)) }
      sleep(res["delay"] / 1000.0) unless res["delay"].nil?
      return nil, RuntimeError.new("the connection was lost") if res["lost"] == true
      said = sure { reply(want, res, got) }
      text = bytes_of(said["body"])
      status = said["status"] || 200
      # A body that is no JSON is marked, as the SDK's own transport marks it.
      made = {
        "status" => status, "headers" => (said["headers"] || {}).transform_keys(&:downcase),
        "json" => -> { text.empty? ? nil : JSON.parse(text) }, "unreadable" => !text.empty? && !json?(text),
      }
      # A download is a stream, as the SDK's own transport answers one.
      streamed = (fetchdef["transfer"] || {})["direction"] == "read" && status.between?(200, 299)
      [made.merge(streamed ? { "stream" => [text].each } : { "body" => text }), nil]
    end

    def json?(text)
      JSON.parse(text)
      true
    rescue JSON::ParserError, EncodingError
      false
    end

    def open_client(how)
      @lines = []
      lines = @lines
      logger = Object.new
      logger.define_singleton_method(:puts) { |line| lines << line.to_s }
      feature = (how["feature"] || @kase["feature"] || [])
        .map { |one| one["name"] == "test" ? mocked(one) : one }
      feature += [{ "name" => "log", "active" => true, "logger" => logger }] if H.featured?("log")
      # What the project starts for every client would add to the requests of a case.
      started = (H::CONFIG["feature"] || {}).keys
        .select { |name| Runner.turned_on?({}, name) && feature.none? { |one| name == one["name"] } }
      headers = { "headers" => { "x-canary" => H::CANARY, "cookie" => "sid=#{COOKIE}" } }
      opts = {
        "base" => @kase["origin"]["api"], "path" => { "prefix" => "", "suffix" => "" },
        "system" => { "fetch" => ->(url, fetchdef) { answer(url, fetchdef) } },
      }.merge(@open ? headers : H.credentialed(headers), how["options"] || @kase["options"] || {})
      opts["feature"] = feature + started.map { |name| { "name" => name, "active" => false } }
      @client = ProjectNameSDK.new(Runner.filled(Runner.translated(opts)))
      start
    end

    def run_step(step)
      @at = [@at[0] + 1, 0]
      @wire = (step["wire"] || []).dup
      open_client(step["client"] || {}) if @client.nil? || !step["client"].nil?
      ctrl = { "explain" => {} }.merge(step["ctrl"] || {})
      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      got = err = nil
      begin
        got = Timeout.timeout(10) { call(step, ctrl) }
      rescue StandardError, NotImplementedError => e
        err = e
      end
      took = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - began) * 1000).floor
      left = token
      @token = left unless left.nil?
      note("wire", "#{@wire.length} more were to follow") unless @wire.empty?
      out = step["out"] || {}
      (ended(out, err, took) + outcome(out, got, left)).each { |what| note("out", what) }

      # A token's own URL is all that shows a link.
      lacks = { "lacks" => [*OWN, STEM, *@kase["secret"]] }
      shown = {
        "error" => err.nil? ? "" : H.quoted(err), "explain" => JSON.generate(ctrl["explain"]), "log" => @lines.join("\n"),
        "token" => JSON.generate((left || {}).merge("url" => "")), "feature" => H.kept(@client),
      }
      shown.each do |name, text|
        ProjectNameBinaryCorpus.misses(text, lacks, "its #{name}").each { |what| note("secret", what) }
      end
    end

    # How a call ended, against what the case says of it.
    def ended(out, err, took)
      want = out["err"]
      found = took < out["took"].to_i ? ["it took no more than #{took} ms"] : []
      found << "the call was to fail" if !want.nil? && err.nil?
      code = err.respond_to?(:code) ? err.code : nil
      found << "the call failed: #{code} #{err.class}: #{err.message} #{err.backtrace&.first}" if want.nil? && !err.nil?
      unless want.nil? || err.nil?
        held = { "code" => code, "status" => err.respond_to?(:status) ? err.status : nil }
        found += ProjectNameBinaryCorpus.differs(held, want.slice("code", "status"), "the error")
        found += ProjectNameBinaryCorpus.misses(err.message, want, "the message #{err.message}")
      end
      found + (out["kept"] || {}).flat_map do |name, kept|
        ProjectNameBinaryCorpus.differs(H.record(@client, name), kept, name)
      end
    end
  end

  # Runs each case of a section that this SDK can drive, and says how many that were.
  # `kind` answers what a case needs that this SDK lacks (`missing`), and runs one (`run`).
  def self.run_section(test, name, kind)
    section = "feature.binary.#{name}"
    corpus = ProjectNameOmni.corpus(File.join(__dir__, "..", "..", "..", "SDKREL", ".sdk", "test", "test.json"))
    held = ((corpus["feature"] || {})["binary"] || {})[name]
    test.skip("#{section}: no such section in this project's corpus") if held.nil?
    cases = held["set"] || []
    test.refute_empty cases, "corpus section #{section} holds ZERO cases"

    failed = []
    ran = 0
    cases.each do |kase|
      lacking = kind.missing(kase)
      unless lacking.nil?
        puts "\nskip \"#{kase["name"]}\": needs #{lacking}, which this SDK does not have"
        next
      end
      ran += 1
      begin
        failed.concat(kind.run(kase).map { |what| "#{kase["name"]}: #{what}" })
      rescue StandardError => e
        failed << "#{kase["name"]}: threw: #{e.full_message(highlight: false)}"
      end
    end
    puts "\n#{section}: ran #{ran} of #{cases.length} case(s)"
    test.assert_empty failed, "#{section}: #{failed.length} finding(s)\n  #{failed.join("\n  ")}"
    test.skip("#{section}: inert (this SDK can drive none of its cases)") if ran.zero?
  end
end
