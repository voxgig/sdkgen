# ProjectName SDK feature corpus test
#
# Feature behaviour, driven by the SHARED corpus.
#
# The same route primary_utility_test.rb takes for the utilities:
# language-neutral cases in .sdk/test/test.json, executed against THIS
# generated SDK. The feature is the ordinary class, built by the generated
# config, installed by the generated constructor, and driven by a real entity
# operation. Not a miniature of the pipeline, which can only be as right as
# the miniature.
#
# Everything in a case is data. The one piece ruby writes for itself is
# turning scripted responses into a fetcher, through the documented
# `utility.fetcher` override.

require "minitest/autorun"
require "json"
require "uri"
require_relative "../ProjectName_sdk"
require_relative "omni"
require_relative "runner"

class FeatureCorpusTest < Minitest::Test

  # Features with a corpus section are read from the corpus itself (see
  # test_feature_corpus), so a project-authored section - a custom feature
  # added under .sdk/test/feature/ - runs without editing this file. An SDK
  # generated without a listed feature still skips, not fails.

  # The standard operation names, in the order the runner prefers them.
  FEATURE_CORPUS_OPS = %w[load list create update patch remove].freeze

  DIRECT = { "key" => "direct", "accessor" => "", "entity" => "", "op" => "direct" }.freeze

  def corpus
    ProjectNameOmni.corpus(File.join(__dir__, "..", "SDKREL", ".sdk", "test", "test.json"))
  end

  # A scripted transport built from a case's `res` list. Responses are
  # consumed in order and the last one repeats, so a case that does not care
  # how many attempts happen need only declare one.
  #
  # Returns the shape the real fetcher returns: a [response, err] PAIR, with
  # the parsed body behind a `json` lambda and `body` as the raw string. A
  # script that only set `body` would look like an empty result, which reads
  # as a feature defect rather than a mis-shaped script. Each URL it is sent
  # is kept in `sent`, when it arrived in `times`, and its method, headers and
  # body in `got`; a `cut` response is one whose body stops before its end.
  def scripted_fetcher(res, sent = [], times = [], got = [])
    n = -1
    lock = Mutex.new
    lambda do |_ctx, fullurl, fetchdef|
      at = lock.synchronize do
        sent << fullurl
        fetchdef = fetchdef.is_a?(Hash) ? fetchdef : {}
        got << { "method" => fetchdef["method"], "headers" => (fetchdef["headers"] || {}).dup,
                 "body" => fetchdef["body"] }
        times << Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
        n += 1
      end
      spec = {}
      if res.is_a?(Array) && !res.empty?
        i = at >= res.length ? res.length - 1 : at
        spec = res[i] || {}
      end

      # A delay answers that many ms later: this transport cannot be stopped.
      sleep(spec["delay"] / 1000.0) unless spec["delay"].nil?

      return [nil, RuntimeError.new("scripted transport failure")] if spec["throw"] == true

      status = spec["status"].nil? ? 200 : spec["status"].to_i
      body = spec["body"].nil? ? {} : spec["body"]

      if spec["cut"] == true
        raw = JSON.generate(body)
        return [{
          "status" => status,
          "statusText" => status < 400 ? "OK" : "ERR",
          "headers" => (spec["headers"] || {}).dup,
          "json" => -> { nil },
          "body" => raw[0, raw.length / 2],
          "unreadable" => true,
        }, nil]
      end

      [{
        "status" => status,
        "statusText" => status < 400 ? "OK" : "ERR",
        "headers" => (spec["headers"] || {}).dup,
        "json" => -> { body },
        "body" => JSON.generate(body),
      }, nil]
    end
  end

  def path_of(name)
    ProjectNameTestRunner.path_of(name)
  end

  def place(node, path, value, replace = false)
    ProjectNameTestRunner.place(node, path, value, replace)
  end

  # A case names an option by its id, or a path it was set at, and may give
  # it in a former form: each is placed where this SDK sets it, before tokens
  # are read, so a token stays as the case wrote it.
  def translated(kase)
    options = ProjectNameTestRunner.translated((kase["options"] || {}).merge("feature" => kase["feature"]))
    keys = path_of("feature").split(".")
    holder = keys[0...-1].reduce(options) { |node, key| node.is_a?(Hash) ? node[key] : nil }
    feature = holder.is_a?(Hash) ? holder.delete(keys[-1]) : nil
    kase.merge("options" => options, "feature" => feature)
  end

  # A case's features, and off where the case does not name it: the mock
  # transport, so test mode answers from the case's script, and each feature the
  # project starts for every client.
  def scripted(opts, feature)
    listed = feature.nil? || feature.is_a?(Array)
    named = listed ? (feature || []).map { |item| item.is_a?(Hash) ? item["name"] : nil } : feature.keys
    off = {}
    (ProjectNameConfig.shared_config["feature"] || {}).each_key do |name|
      next if named.include?(name) || !("test" == name ? listed : ProjectNameTestRunner.turned_on?({}, name))
      path = path_of("feature.#{name}.active")
      own = path_of("feature") + ".#{name}."
      if path.start_with?(own)
        place(off, "#{name}.#{path.delete_prefix(own)}", false)
      else
        place(opts, path, false)
      end
    end
    unless off.empty?
      feature = listed ? (feature || []) + off.map { |name, own| { "name" => name }.merge(own) } : feature.merge(off)
    end
    place(opts, path_of("feature"), feature, true)
  end

  # Build a client the way a caller would.
  #
  # A case's `options` are client options beside its features: a credential,
  # a seam, even `test` itself. A key a token became is a dotted path.
  def build_client(kase, sent = [], times = [], got = [])
    opts = {}
    place(opts, path_of("test.active"), true)
    given = {}
    (kase["options"] || {}).each { |key, val| place(given, key, val) }
    extended(given)
    opts.merge!(given)
    server_variables(opts)
    scripted(opts, kase["feature"])
    place(opts, path_of("utility"), { "fetcher" => scripted_fetcher(kase["res"], sent, times, got) }, true)
    # Outside test mode each required option is set, but the one a refusal names.
    left = kase["refused"].to_s[/the (\S+) option is required/, 1]
    ProjectNameSDK.new(ProjectNameTestRunner.filled(opts, left))
  end

  # A live client is refused without a server variable its base URL names and
  # the API leaves empty, so each one a case leaves out takes test mode's value.
  def server_variables(opts)
    at = ->(node, path) { path.split(".").reduce(node) { |here, key| here.is_a?(Hash) ? here[key] : nil } }
    return unless false == at.(opts, path_of("test.active"))
    own = ProjectNameConfig.shared_config["options"] || {}
    base = at.(opts, path_of("base"))
    base = at.(own, path_of("base")) if base.nil?
    (base.is_a?(String) ? base : "").scan(/\{([A-Za-z0-9_]+)\}/).each do |(name)|
      path = path_of("server.variable") + "." + name
      next unless [nil, ""].include?(at.(opts, path)) && [nil, ""].include?(at.(own, path))
      place(opts, path, "test-" + name)
    end
  end

  # Every operation this SDK declares, in a stable order.
  #
  # The corpus cannot name an entity - it is shared by SDKs with none in
  # common - so the runner finds them here. An entity accessor is a
  # capitalised client method whose result answers get_name.
  def candidates(client)
    found = {}
    client.public_methods(false).each do |m|
      name = m.to_s
      next unless name[0] =~ /[A-Z]/
      ent = begin
        client.public_send(m)
      rescue StandardError
        next
      end
      next unless ent.respond_to?(:get_name)
      entname = begin
        ent.get_name
      rescue StandardError
        next
      end
      next unless entname.is_a?(String) && !entname.empty?
      found[entname] = [name, ent]
    end

    out = []
    found.keys.sort.each do |entname|
      accessor, ent = found[entname]
      FEATURE_CORPUS_OPS.each do |opname|
        next unless ent.respond_to?(opname)
        out << { "key" => "#{entname}.#{opname}", "accessor" => accessor, "op" => opname }
      end
    end

    safe = { "list" => 0, "load" => 1 }
    out.sort_by { |o| [safe.fetch(o["op"], 2), o["key"]] }
  end

  def invoke(client, op, ctrl, args = nil)
    client.public_send(op["accessor"]).public_send(op["op"], (args || {}).dup, ctrl)
  end

  # The method and the path of the request an operation sends against a plain
  # 200 with no feature active; nil where the call does not complete.
  def request_sent(cand, args = nil)
    sent = []
    got = []
    begin
      invoke(build_client({}, sent, [], got), cand, {}, args)
    rescue StandardError
      return nil
    end
    got.empty? ? nil : [got[0]["method"], sent[0].to_s[/\A[^?#]*/].sub(%r{/+\z}, "")]
  end

  # Whether a write to one path drops what a cache holds of another: the same
  # path, one below it, or its parent.
  def drops?(write, path)
    path == write || path.start_with?("#{write}/") || path == write.rpartition("/")[0]
  end

  ITEM_ARGS = { "id" => "corpus-item" }.freeze

  # A write of the read's entity (#ITEM) that completes when driven with
  # ITEM_ARGS. In a case with a cache, it drops the read.
  def usable_item(read, cached)
    candidates(build_client({})).each do |cand|
      next unless cand["accessor"] == read["accessor"] && %w[update patch remove].include?(cand["op"])

      method, path = request_sent(cand, ITEM_ARGS)
      return cand if ![nil, "GET"].include?(method) && (!cached || drops?(path, read["path"]))
    end
    nil
  end

  # Pick operations by DRIVING them. Declared operations are not all callable
  # with no arguments, and a case failing for that reason would read as a
  # feature defect. So would one driving an op that a feature of the case does
  # not act on.
  def usable_ops(want, acts)
    picked = []
    probe = build_client({})
    candidates(probe).each do |cand|
      next unless acts["ops"].all? { |ops| ops.include?(cand["op"]) }
      next if acts["numbered"] && !pages_by_number?(probe, cand)
      next if acts["whole"] && !answers_whole?(probe, cand)

      method, path = request_sent(cand)
      next if method.nil? || !acts["methods"].all? { |methods| methods.include?(method) }
      next if block_given? && !yield(cand, path)

      picked << cand
      break if picked.length >= want
    end
    picked
  end

  READ_OPS = ["list", "load"].freeze
  WRITE_OPS = ["create", "update", "patch", "remove"].freeze

  # A read and a write of one entity (#READ, #WRITE), a read being sent as a
  # GET and a write as anything else. In a case with a cache, the write drops
  # the read.
  def usable_pair(cached)
    reads = []
    candidates(build_client({})).each do |cand|
      reading = READ_OPS.include?(cand["op"])
      own = reads.select { |r| r["accessor"] == cand["accessor"] }
      next unless reading || (!own.empty? && WRITE_OPS.include?(cand["op"]))

      method, path = request_sent(cand)
      next if method.nil? || reading != (method == "GET")

      op = cand.merge("path" => path)
      if reading
        reads << op
        next
      end
      read = own.find { |r| !cached || drops?(path, r["path"]) }
      return { "read" => read, "write" => op, "item" => usable_item(read, cached) } unless read.nil?
    end
    nil
  end

  # #OTHER: an operation of another entity, one that every feature of the case
  # acts on. In a case with a cache, the write of the pair drops nothing of it.
  def usable_other(pair, acts, cached)
    usable_ops(1, acts) do |cand, path|
      cand["accessor"] != pair["read"]["accessor"] && !(cached && drops?(pair["write"]["path"], path))
    end.first
  end

  # An operation's endpoints, read from the client's config.
  def points_of(client, op)
    entity, opname = op["key"].split(".", 2)
    node = client.get_root_ctx.config
    ["entity", entity, "op", opname, "points"].each { |key| node = node.is_a?(Hash) ? node[key] : nil }
    node.is_a?(Array) ? node : []
  end

  def action_of(point)
    select = (point.is_a?(Hash) ? point["select"] : nil) || {}
    [select["$action"], select["exist"] || []]
  end

  # #ACTION and #ACTNAME: an operation with an action every endpoint carrying it
  # needs a field for. An operation's only endpoint is taken without that check.
  def usable_action
    probe = build_client({})
    candidates(probe).each do |cand|
      points = points_of(probe, cand)
      next if points.length < 2
      points.each do |point|
        name = action_of(point)[0]
        next unless name.is_a?(String) && !name.empty?
        return [cand, name] if points.all? { |other| action_of(other)[0] != name || !action_of(other)[1].empty? }
      end
    end
    nil
  end

  # #ALT and #ACCEPT: an operation whose one endpoint declares a response type
  # beside its first, driven as usable_ops drives an op.
  def usable_alt
    probe = build_client({})
    candidates(probe).each do |cand|
      points = points_of(probe, cand)
      next unless points.length == 1
      alts = ((points[0]["response"] || {})["alternatives"]) || []
      accept = alts.empty? ? nil : (alts[0] || {})["media"]
      next unless accept.is_a?(String) && !accept.empty?
      begin
        invoke(build_client({}), cand, {})
      rescue StandardError
        next
      end
      return [cand, accept]
    end
    nil
  end

  # Each option written #SINK or #FAILSINK becomes a lambda keeping what it is
  # called with in `sunk`; #FAILSINK then raises.
  def sinks(node, sunk)
    case node
    when "#SINK", "#FAILSINK"
      lambda do |value|
        sunk << value
        raise "corpus sink failure" if node == "#FAILSINK"
      end
    when Array
      node.map { |n| sinks(n, sunk) }
    when Hash
      node.each_with_object({}) { |(k, v), h| h[k] = sinks(v, sunk) }
    else
      node
    end
  end

  # The cases of `paging` name the page and the cursor in their usual way and start
  # at page 1. A model or a project can name them otherwise, so the options do.
  def from_page_one(features)
    return features unless features.is_a?(Array)
    usual = { "start" => 1, "param" => { "page" => "page", "cursor" => "cursor" } }
    features.map { |item| item.is_a?(Hash) && item["name"] == "paging" ? usual.merge(item) : item }
  end

  # A `refused` case builds no client: construction fails, naming the text.
  def refusal(kase, label)
    begin
      build_client({ "feature" => sinks(kase["feature"], []), "options" => kase["options"],
                     "refused" => kase["refused"] })
    rescue StandardError => e
      assert e.message.include?(kase["refused"]),
             "#{label}: refused with #{e.message.inspect}, which does not name #{kase['refused']}"
      return
    end
    flunk "#{label}: the client was built, want it refused naming #{kase['refused']}"
  end

  # Read one operation through the entity's stream; how many it yields.
  def stream_call(client, op, ctrl, args = nil)
    client.public_send(op["accessor"]).stream(op["op"], (args || {}).dup, { "ctrl" => ctrl }).count
  end

  # #HMAC: a declared scheme that signs, sent alone; where the case carries
  # `format`, one that signs with exactly that compiled format.
  def signing_scheme(client, format)
    config = client.get_root_ctx.config
    sets = config["sets"]
    alone = sets.is_a?(Array) ? sets.select { |s| (s["scheme"] || []).length == 1 }.map { |s| s["scheme"][0]["name"] } : nil
    (config["schemes"] || []).find do |s|
      "hmac" == s["kind"] && (alone.nil? || alone.include?(s["name"])) && (format.nil? || s["hmac"] == format)
    end
  end

  # The other scheme tokens: the first declared scheme of the kind that a set
  # sends alone, read from the sets, where a scheme that refreshes its token has
  # its own kind.
  KIND_TOKENS = { "#APIKEY" => "apikey", "#BEARER" => "bearer", "#BASIC" => "basic",
                  "#CLIENT" => "client", "#REFRESH" => "refresh" }.freeze

  SCHEME_TOKENS = (KIND_TOKENS.keys + ["#HMAC"]).freeze

  def sets_of(client)
    sets = client.get_root_ctx.config["sets"]
    sets.is_a?(Array) ? sets : []
  end

  def scheme_tokens(client, format)
    alone = sets_of(client).select { |s| (s["scheme"] || []).length == 1 }.map { |s| s["scheme"][0] }
    tokens = {}
    KIND_TOKENS.each do |tok, kind|
      scheme = alone.find { |s| kind == s["kind"] }
      tokens[tok] = scheme["name"] unless scheme.nil?
    end
    signing = signing_scheme(client, format)
    tokens["#HMAC"] = signing["name"] unless signing.nil?
    tokens
  end

  # Every scheme a set sends, once.
  def declared_schemes(client)
    sets_of(client).flat_map { |s| s["scheme"] || [] }.uniq { |s| s["name"] }
  end

  # A case's `credential` gives values by scheme token and slot, each set by
  # the id of the option the slot binds; or names the first token whose scheme
  # binds no option for a slot the case gives.
  def credential_options(client, credential, tokens)
    options = {}
    (credential || {}).each do |tok, slots|
      scheme = declared_schemes(client).find { |s| tokens[tok] == s["name"] }
      (slots || {}).each do |slot, value|
        id = ((scheme || {})["slot"] || {})[slot]
        return [options, tok] unless id.is_a?(String)
        options[id] = value
      end
    end
    [options, nil]
  end

  # A case with `required: true` runs only where a client made without its
  # credential is refused: a set lists one, and no feature the model switches
  # on supplies it later. With `required: false`, only where the sets list
  # none.
  def required_lacking(client, kase)
    return nil unless [true, false].include?(kase["required"])
    sets = sets_of(client)
    listed = sets.any? { |s| !(s["credential"] || []).empty? }
    supplied = %w[secrets station].any? { |name| ProjectNameTestRunner.turned_on?({}, name) }
    if kase["required"]
      return listed && !supplied ? nil : "a credential the project requires"
    end
    !sets.empty? && !listed ? nil : "a credential the project does not require"
  end

  def header_of(headers, name)
    pair = (headers || {}).find { |k, _| k.to_s.downcase == name.downcase }
    pair.nil? ? nil : pair[1]
  end

  # What a request carries where a scheme places its credential: a header,
  # query parameter or cookie by name, or the header a signature goes in.
  def carried(url, headers, scheme)
    signs = "hmac" == scheme["kind"]
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : {}
    where = signs ? "header" : (auth["in"].nil? ? "header" : auth["in"])
    name = (signs ? (scheme["hmac"] || {})["header"] : (auth["name"].nil? ? "Authorization" : auth["name"])).to_s
    found = if "query" == where
              URI.decode_www_form(url.query || "").select { |k, _| k == name }.map { |_, v| v }
            elsif "cookie" == where
              header_of(headers, "cookie").to_s.split(";").map(&:strip)
                .select { |piece| piece.start_with?(name + "=") }.map { |piece| piece[(name.length + 1)..] }
            else
              have = header_of(headers, name)
              have.nil? ? [] : [have.to_s]
            end
    held = found.reject { |value| "" == value }
    held.empty? ? nil : held.join(", ")
  end

  def formed(scheme, value)
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : {}
    where = auth["in"].nil? ? "header" : auth["in"]
    prefix = "header" == where && auth["prefix"].is_a?(String) ? auth["prefix"] : ""
    prefix.empty? ? value : "#{prefix} #{value}"
  end

  # A body stated as a map is compared as the map the request's body
  # encodes, by the content type it names.
  def decoded(headers, body)
    text = body.is_a?(String) ? body : ""
    if header_of(headers, "content-type").to_s.match?(%r{\Aapplication/x-www-form-urlencoded\b}i)
      return URI.decode_www_form(text).to_h
    end
    JSON.parse(text)
  rescue JSON::ParserError
    body
  end

  # A token endpoint scripted as the case's own `res` scripts the API. A
  # feature asks it through system.fetch, beneath the transport.
  def exchange_fetch(res, sent, got)
    answer = scripted_fetcher(res || [{ "status" => 200, "body" => {} }], sent, [], got)
    ->(url, fetchdef) { answer.call(nil, url, fetchdef) }
  end

  # An `extend` entry a case names becomes a feature of that name whose stages
  # do nothing, as an instance a caller extends the client with.
  def extended(given)
    keys = path_of("extend").split(".")
    holder = keys[0...-1].reduce(given) { |node, key| node.is_a?(Hash) ? node[key] : nil }
    list = holder.is_a?(Hash) ? holder[keys[-1]] : nil
    return unless list.is_a?(Array)

    holder[keys[-1]] = list.map do |entry|
      next entry unless entry.is_a?(Hash) && entry["name"].is_a?(String)

      feature = ProjectNameBaseFeature.new
      feature.version = "0.0.0"
      # Ruby has no open object: only the keys the base feature can hold.
      entry.each { |key, value| feature.public_send("#{key}=", value) if feature.respond_to?("#{key}=") }
      feature
    end
  end

  # Each request a case expects, in order: its path, its whole query, the
  # headers it names, matched in any case and nil where one must be absent,
  # its body, and the credential each scheme it names places. A path is
  # compared without its leading slash, which an SDK with no base omits.
  def check_sent(sent, got, expect, label, schemes = [])
    assert_equal expect.length, sent.length, "#{label}: requests sent: #{sent.join(' | ')}"
    expect.each_with_index do |want, i|
      url = URI.parse(sent[i])
      unless want["path"].nil?
        assert_equal want["path"].sub(%r{\A/+}, ""), url.path.to_s.sub(%r{\A/+}, ""),
                     "#{label}: request #{i} path"
      end
      unless want["query"].nil?
        query = URI.decode_www_form(url.query || "").to_h
        assert_equal want["query"], query, "#{label}: request #{i} query"
      end
      (want["headers"] || {}).each do |hname, hwant|
        pair = got[i]["headers"].find { |k, _| k.to_s.downcase == hname.downcase }
        have = pair.nil? ? nil : pair[1]
        if hwant.nil?
          assert_nil have, "#{label}: request #{i} header #{hname}"
        else
          assert_equal hwant, have, "#{label}: request #{i} header #{hname}"
        end
      end
      unless want["body"].nil?
        body = want["body"].is_a?(String) ? got[i]["body"] : decoded(got[i]["headers"], got[i]["body"])
        assert_equal want["body"], body, "#{label}: request #{i} body"
      end
      next unless want.key?("credential")

      # nil: no declared scheme's place carries anything.
      each = want["credential"].nil? ? schemes.map { |s| [s["name"], nil] } : want["credential"].to_a
      each.each do |sname, value|
        scheme = schemes.find { |s| sname == s["name"] }
        refute_nil scheme, "#{label}: request #{i}: no declared scheme #{sname}"
        has = carried(url, got[i]["headers"], scheme)
        if true == value
          refute_nil has, "#{label}: request #{i} carries no credential for #{sname}"
        elsif value.nil?
          assert_nil has, "#{label}: request #{i} credential for #{sname}"
        else
          assert_equal formed(scheme, value.to_s), has, "#{label}: request #{i} credential for #{sname}"
        end
      end
    end
  end

  # One step: it may wait before its call, may add request headers for its
  # call, may cancel its call `cancel` ms after it starts, and may pass `args`
  # as the operation's first argument. A `stream` step reads the operation
  # through stream, and `items` is how many it yields. The call must settle
  # `within` ms of its start.
  def step_call(client, op, step, ctrl)
    sleep(step["wait"] / 1000.0) unless step["wait"].nil?
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    unless step["cancel"].nil?
      deadline = started + step["cancel"] / 1000.0
      ctrl = ctrl.merge("signal" => -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline })
    end
    begin
      step_once(client, op, step, ctrl)
    ensure
      took = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      if !step["within"].nil? && took > step["within"]
        raise "#{op['key']}: settled after #{took} ms, want within #{step['within']} ms"
      end
    end
  end

  def step_once(client, op, step, ctrl)
    # A step's headers are its call's own, passed through the control.
    unless step["headers"].nil?
      ctrl = ctrl.merge("headers" => (ctrl["headers"] || {}).merge(step["headers"]))
    end
    # A `direct` step is a raw request, which fails unless it answers 2xx.
    unless step["direct"].nil?
      res = client.direct(step["direct"].merge("ctrl" => ctrl))
      raise(res["err"] || "direct: #{res['status']}") unless res["ok"] == true
      return res
    end
    if step["stream"] == true
      items = stream_call(client, op, ctrl, step["args"])
      assert_equal step["items"], items, "#{op['key']}: items streamed" unless step["items"].nil?
      return items
    end
    invoke(client, op, ctrl, step["args"])
  end

  # Runs a step once, or with `together: N` as N overlapping calls, and
  # returns each call's error or nil.
  def calls(client, op, step, ctrl)
    Array.new((step["together"] || 1).to_i) do
      Thread.new do
        step_call(client, op, step, ctrl)
        nil
      rescue StandardError => e
        e
      end
    end.map(&:value)
  end

  # The most requests seen in any window of `ms`.
  def busiest(sent, ms)
    sent.map { |from| sent.count { |t| from <= t && t < from + ms } }.max || 0
  end

  # Replace #OPn throughout a case, keys included.
  def resolve(node, tokens)
    case node
    when String
      out = node.dup
      tokens.each { |tok, val| out = out.gsub(tok, val) }
      out
    when Array
      node.map { |n| resolve(n, tokens) }
    when Hash
      node.each_with_object({}) { |(k, v), h| h[resolve(k, tokens)] = resolve(v, tokens) }
    else
      node
    end
  end

  # #WAS and #NOW: a former path of one option alone, and the path that
  # option is set at now; #RETIRED: an option that is retired; #REQUIRED: a
  # required one that a test client, which is refused for none, starts without.
  # Each is one a case's options can hold: none is in the feature or utility
  # map, which its client is given whole.
  def option_tokens
    whole = [path_of("feature"), path_of("utility")]
    held = ->(path) { whole.none? { |at| path == at || path.start_with?(at + ".") } }
    entries = ProjectNameUtilities::OPTION.keys.sort.map { |id| ProjectNameUtilities::OPTION[id] }
    sole = lambda do |path|
      held.call(path) && entries.count { |e| e["active"] == true && (e["was"] || []).include?(path) } == 1
    end
    tokens = {}
    moved = entries.find do |e|
      e["active"] == true && held.call(e["path"]) && (e["was"] || []).any? { |was| sole.call(was) }
    end
    unless moved.nil?
      tokens["#WAS"] = moved["was"].find { |was| sole.call(was) }
      tokens["#NOW"] = moved["path"]
    end
    retired = entries.find { |e| !e["retired"].nil? && held.call(e["path"]) }
    tokens["#RETIRED"] = retired["path"] unless retired.nil?
    start = ProjectNameSDK.test(nil, nil).options
    required = entries.find do |e|
      e["active"] == true && e["required"] == true && e["feature"].nil? && held.call(e["path"]) &&
        [nil, ""].include?(ProjectNameTestRunner.walk(start, e["path"]))
    end
    tokens["#REQUIRED"] = required["path"] unless required.nil?
    tokens
  end

  # The highest #OPn a case mentions.
  def tokens_used(kase)
    JSON.generate(kase).scan(/#OP(\d+)/).flatten.map(&:to_i).max || 0
  end

  def member(actual, key)
    return [nil, false] if actual.nil?
    return [actual[key], true] if actual.is_a?(Hash) && actual.key?(key)
    return [actual.public_send(key), true] if actual.respond_to?(key)
    [nil, false]
  end

  # Assert that `actual` contains `expect`, recursively. Cases assert only
  # the fields they are about, so a full equality check would force every
  # case to restate the whole record.
  def subset(actual, expect, path)
    if expect.is_a?(Hash)
      expect.each do |k, want|
        got, found = member(actual, k)
        assert found, "#{path}.#{k}: no such member"
        subset(got, want, "#{path}.#{k}")
      end
      return
    end

    if expect.is_a?(Array)
      assert actual.is_a?(Array) && actual.length == expect.length,
             "#{path}: want #{expect.length} item(s), got #{actual.inspect}"
      expect.each_with_index { |want, i| subset(actual[i], want, "#{path}[#{i}]") }
      return
    end

    if expect.is_a?(Numeric)
      assert actual.is_a?(Numeric), "#{path}: expected a number, got #{actual.inspect}"
      # Money is float arithmetic; compare with a tolerance far below any
      # amount a case states.
      assert (actual.to_f - expect.to_f).abs < 1e-9,
             "#{path}: got #{actual.inspect}, want #{expect.inspect}"
      return
    end

    assert_equal expect, actual, path
  end

  # Whether this SDK was generated with the feature: a client switching on
  # one it was not is refused at construction.
  def generated?(name)
    f = ProjectNameConfig.shared_config["feature"]
    f.is_a?(Hash) && !f[name].nil?
  end

  # What some features act on: a list for each `ops` option, which names
  # operations, and for each `methods` option, which names request methods. The
  # cases of `paging` script a list that is asked for by page number, and those
  # of `streaming` an answer that is the list alone.
  def acts_on(features)
    config = ProjectNameConfig.shared_config["feature"] || {}
    acts = %w[ops methods].to_h do |key|
      [key, features.map { |name| config.dig(name, "options", key) }.select { |list| list.is_a?(Array) }]
    end
    acts.merge("numbered" => features.include?("paging") && generated?("paging"),
               "whole" => features.include?("streaming") && generated?("streaming"))
  end

  # Whether every endpoint of an operation is asked for by page number and
  # keeps the parts of a page where the cases of `paging` script them.
  def pages_by_number?(client, op)
    points_of(client, op).all? do |point|
      form = point.dig("transform", "page") || {}
      at = ->(part) { form[part].to_s.delete("`") }
      query = (point.dig("args", "query") || []).flat_map { |arg| [arg["name"], arg["orig"]] }
      body = point["fields"] || []
      point["kind"] != "graphql" && at.("cursor").empty? &&
        ["", "body.next"].include?(at.("next")) && ["", "body.has_more"].include?(at.("more")) &&
        !body.include?("page") && !body.include?("cursor") &&
        (query.include?("page") || !query.include?("cursor"))
    end
  end

  # Whether every endpoint of an operation answers with its records alone, and
  # not under a field of the body, as many APIs and all of GraphQL do.
  def answers_whole?(client, op)
    points_of(client, op).all? { |point| [nil, "", "`body`"].include?(point.dig("transform", "res")) }
  end

  # What a case may drive as `#OP1` and `#OP2`: each of its features acts on them.
  def acting_ops(*features)
    acts = acts_on(features)
    (@acting ||= {})[acts] ||= usable_ops(2, acts)
  end

  def record(client, name)
    # A corpus key is any manifest item name, so it may carry characters
    # (foo-bar, foo.2) that cannot form a Ruby instance-variable name. The
    # probe uses this lookup to SKIP such a section, so answer nil rather
    # than letting instance_variable_get raise NameError for a feature this
    # SDK could never have stored under that name anyway.
    return nil unless name.match?(/\A[A-Za-z0-9_]+\z/)

    client.instance_variable_get(:"@_#{name}")
  end

  def features_of(kase)
    spec = kase["feature"]
    return spec.map { |f| f.is_a?(Hash) ? f["name"] : nil } if spec.is_a?(Array)

    spec.is_a?(Hash) ? spec.keys.sort : []
  end

  # The first feature a case composes that this SDK neither generates nor is
  # extended with by the case. Such a case is skipped rather than failed.
  def missing_feature(kase, have)
    extend = (kase["options"] || {})["extend"]
    carried = extend.is_a?(Array) ? extend.map { |f| f.is_a?(Hash) ? f["name"] : nil } : []
    features_of(kase).each do |name|
      next unless name.is_a?(String)
      next if carried.include?(name)

      have[name] = generated?(name) unless have.key?(name)
      return name unless have[name]
    end
    nil
  end

  # The first option a case sets that the model switched off: one retired, or a
  # feature's own, which validation refuses. The case is skipped too. It may name
  # the option by the key the feature's source reads.
  def missing_option(kase)
    given = []
    visit = lambda do |node, prefix|
      next unless node.is_a?(Hash)

      node.each do |key, value|
        given << "#{prefix}#{key}"
        visit.call(value, "#{prefix}#{key}.")
      end
    end
    feature = kase["feature"]
    visit.call(kase["options"], "")
    visit.call(feature, "feature.")
    feature.each { |item| visit.call(item, "feature.#{item['name']}.") } if feature.is_a?(Array)
    options = ProjectNameUtilities::OPTION
    options.keys.sort.find do |id|
      entry = options[id]
      off = !entry["retired"].nil? || (!entry["feature"].nil? && !entry["active"])
      off && !([id, entry["path"], "feature.#{entry['feature']}.#{entry['key']}"] & given).empty?
    end
  end

  # Every case of a section was skipped, each for the reason printed: this SDK
  # lacks what they need, which is no failure of it.
  def inert(section)
    puts "#{section}: inert (this SDK can drive none of its cases)"
  end

  # The slot the corpus drives: the first read slot, by entity then slot name,
  # that its entity can also write, neither way needing an argument outside its
  # path. `#SLOT1` names it, and `#MEDIA` is the media type its read declares.
  def slot_for(client)
    entities = ProjectNameConfig.shared_config["entity"] || {}
    accessor = {}
    candidates(client).each { |op| accessor[op["key"].split(".").first] = op["accessor"] }
    slot_of = ->(pt) { act = (pt["select"] || {})["$action"]; act.nil? ? "" : act.to_s }
    entities.keys.sort.each do |entity|
      next if accessor[entity].nil?
      ops = entities[entity]["op"] || {}
      points = ->(name) { (ops[name] || {})["points"] || [] }
      reads = points.call("load").select { |pt| (pt["response"] || {})["kind"] == "raw" && (pt["response"] || {})["binary"] == true }
      writes = %w[update patch create].flat_map { |n| points.call(n) }
        .select { |pt| (pt["body"] || {})["kind"] == "raw" && (pt["body"] || {})["binary"] == true }
      reads.map(&slot_of).uniq.sort.each do |slot|
        read, write = [reads, writes].map { |pts| pts.select { |pt| slot_of.call(pt) == slot } }
        params = path_params(read + write)
        next if write.empty? || params.nil?
        return { "accessor" => accessor[entity], "slot" => slot,
                 "media" => read[0]["response"]["media"].to_s, "params" => params }
      end
    end
    nil
  end

  # A value for each parameter in the paths of some endpoints; nil where one of
  # them needs an argument besides, which no case gives.
  def path_params(points)
    points.reduce({}) do |params, pt|
      names = (pt["parts"] || []).filter_map { |part| part.to_s[/\A\{(.+)\}\z/, 1] }
      return nil unless (((pt["select"] || {})["exist"] || []) - names).empty?
      params.merge(names.to_h { |name| [name, "p1"] })
    end
  end

  # The text a case states as a string or as a repeat rule.
  def case_text(body)
    return body if body.is_a?(String)
    return body["repeat"].to_s * body["times"].to_i if body.is_a?(Hash) && !body["repeat"].nil?
    ""
  end

  # A scripted transport for byte bodies: each answer's body is the case's
  # text as bytes, a download's as the stream the transport answers it with,
  # and every request is kept as it was sent.
  def bytes_fetcher(res, sent)
    n = -1
    lambda do |_ctx, _fullurl, fetchdef|
      n += 1
      headers = {}
      (fetchdef["headers"] || {}).each { |k, v| headers[k.to_s.downcase] = v.to_s }
      body = fetchdef["body"]
      text = if body.nil?
               ""
             elsif body.is_a?(String)
               body
             elsif body.respond_to?(:read)
               body.read.to_s
             else
               out = +""
               body.each { |chunk| out << chunk.to_s }
               out
             end
      sent << { "headers" => headers, "body" => text.dup.force_encoding("UTF-8") }
      spec = res[n < res.length ? n : res.length - 1] || {}
      answer = {}
      (spec["headers"] || {}).each { |k, v| answer[k.to_s.downcase] = v.to_s }
      status = spec["status"].nil? ? 200 : spec["status"].to_i
      bytes = case_text(spec["body"]).b
      json = begin
        bytes.strip.empty? ? nil : JSON.parse(bytes)
      rescue JSON::ParserError
        nil
      end
      reply = { "status" => status, "statusText" => status < 400 ? "OK" : "ERR",
                "headers" => answer, "json" => -> { json } }
      transfer = fetchdef["transfer"]
      if transfer.is_a?(Hash) && transfer["direction"] == "read" && (200..299).cover?(status)
        reply["stream"] = [bytes].each
      else
        reply["body"] = bytes
      end
      [reply, nil]
    end
  end

  # A feature.binary case: one handle call on #SLOT1, and what it resolved
  # to, what it refused with, what the handle records, and what was sent.
  def run_binary_case(kase, ref)
    label = kase["name"].to_s
    sent = []
    opts = {}
    (kase["options"] || {}).each { |key, val| place(opts, key, val) }
    place(opts, path_of("test.active"), true)
    scripted(opts, kase["feature"])
    place(opts, path_of("utility"),
      { "fetcher" => bytes_fetcher(kase["res"] || [{ "status" => 200, "body" => "" }], sent) }, true)
    client = ProjectNameSDK.new(opts)
    ent = client.public_send(ref["accessor"])
    ent.data_set(ref["params"])
    ent.match_set(ref["params"])
    handle = ref["slot"].empty? ? ent.binary : ent.binary(ref["slot"])
    call = kase["slot"] || {}

    got = nil
    err = nil
    begin
      got = if call["call"] == "put"
              handle.put(call["source"], call["opts"], call["ctrl"])
            else
              handle.bytes(call["opts"], call["ctrl"])
            end
    rescue StandardError => e
      err = e
    end

    out = kase["out"] || {}
    if out["err"].nil?
      assert_nil err, "#{label}: failed unexpectedly: #{err.respond_to?(:code) ? err.code : ''} #{err}"
    else
      refute_nil err, "#{label}: was expected to fail, and did not"
      status = /\Astatus:(\d+)\z/.match(out["err"].to_s)
      if status.nil?
        assert_equal out["err"], (err.respond_to?(:code) ? err.code : nil), "#{label}: wrong error code (#{err})"
      else
        assert_equal status[1].to_i, (err.respond_to?(:status) ? err.status : nil), "#{label}: wrong status (#{err})"
      end
    end
    unless out["bytes"].nil?
      assert_equal case_text(out["bytes"]), got.to_s.dup.force_encoding("UTF-8"), "#{label}: bytes"
    end
    subset(handle.info, out["info"], "#{label}: info") unless out["info"].nil?
    if out["sent"].is_a?(Numeric)
      assert_equal out["sent"], sent.length, "#{label}: requests sent"
    elsif !out["sent"].nil?
      refute_empty sent, "#{label}: nothing was sent"
      subset(sent[-1], out["sent"], "#{label}: sent")
    end
  end

  # The binary section drives a slot's handle rather than an operation.
  def run_binary_section(cases, failed)
    ref = slot_for(build_client({}))
    if ref.nil?
      puts "feature.binary: this SDK has no binary slot to drive"
      return
    end
    ran = 0
    cases.each do |raw|
      off = missing_option(raw)
      unless off.nil?
        puts "skip \"#{raw['name']}\": needs the #{off} option, which this SDK does not have"
        next
      end
      kase = resolve(translated(raw), { "#SLOT1" => ref["slot"], "#MEDIA" => ref["media"] })
      label = kase["name"].to_s
      ran += 1
      begin
        run_binary_case(kase, ref)
      rescue Minitest::Assertion, StandardError => e
        failed << (e.message.start_with?(label) ? e.message : "#{label}: #{e.message}")
      end
    end
    return inert("feature.binary") if ran.zero?

    puts "feature.binary: ran #{ran} of #{cases.length} case(s) against slot #{JSON.generate(ref['slot'])}"
  end

  # One case: refused at construction, or its steps run against a client of
  # its options, then what it expects of the requests, the sink and, for a
  # feature section, the feature's own record.
  def run_case(kase, by_key, feature = nil)
    label = kase["name"].to_s
    unless kase["refused"].nil?
      refusal(kase, label)
      return
    end

    sent = []
    times = []
    got = []
    sunk = []
    xsent = []
    xgot = []
    options = (kase["options"] || {}).dup
    unless kase["exchange"].nil?
      place(options, path_of("system.fetch"), exchange_fetch(kase["exchange"]["res"], xsent, xgot))
    end
    client = build_client(kase.merge("feature" => from_page_one(sinks(kase["feature"], sunk)),
                                     "options" => options), sent, times, got)
    schemes = declared_schemes(client)

    # A case-level ctrl is one control object every step shares.
    shared = kase["ctrl"]
    (kase["op"] || []).each do |step|
      op = step["direct"].nil? ? by_key[step["op"]] : DIRECT
      refute_nil op, "#{label}: no operation #{step['op']}"
      ctrl = step["ctrl"] || shared || {}
      wanterr = step["err"]

      calls(client, op, step, ctrl).each do |e|
        if e.nil?
          assert_nil wanterr, "#{label}: #{op['key']} was expected to fail, and did not"
          next
        end
        refute_nil wanterr, "#{label}: #{op['key']} failed unexpectedly: #{e}"
        next unless wanterr.is_a?(String)
        # The CODE, not the message: make_error prefixes and humanises
        # the text, so matching it would pass on any error that
        # happened to mention the word.
        code = e.respond_to?(:code) ? e.code : nil
        assert_equal wanterr, code, "#{label}: wrong error code (#{e})"
      end
    end

    pace = kase["pace"]
    unless pace.nil?
      most = busiest(times, pace["ms"])
      assert most <= pace["max"],
             "#{label}: #{most} requests within #{pace['ms']} ms, want at most #{pace['max']}"
    end

    check_sent(sent, got, kase["sent"], label, schemes) unless kase["sent"].nil?
    xwant = (kase["exchange"] || {})["sent"]
    check_sent(xsent, xgot, xwant, "#{label}: exchange", schemes) unless xwant.nil?
    subset(sunk, kase["sink"], "#{label}: sink") unless kase["sink"].nil?
    subset(record(client, feature), kase["out"], "#{label}: _#{feature}") unless feature.nil?
  end

  def test_corpus_carries_a_feature_section
    # A corpus with no `feature` section is a SKIP, not a failure. Each
    # project carries its OWN materialised copy of .sdk/test/test.json, so a
    # project scaffolded before the section existed legitimately has no cases
    # to run - and a hard assertion here turned that into a red suite in every
    # SDK on the fleet, for a corpus the project had simply not re-pulled yet.
    # The strict check belongs where the corpus is CONTROLLED: sdkgen's own
    # end-to-end lane supplies one and requires the cases to actually run.
    if corpus["feature"].nil?
      skip("this project's test.json has no `feature` section - re-scaffold the " \
           "project with the current create-sdkgen to add it")
    end
  end

  # With every operation needing an argument there is nothing to drive:
  # skip and say so, as the clean test does, rather than fail.
  def test_sdk_has_an_operation_the_corpus_can_drive
    skip("no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive") if acting_ops.empty?
    refute_empty acting_ops
  end

  def test_feature_corpus
    failed = []
    have = {}
    (corpus["feature"] || {}).keys.sort.each do |name|
      section = (corpus["feature"] || {})[name]
      next if section.nil?

      cases = ((section["basic"] || {})["set"]) || []
      refute_empty cases,
                   "corpus section feature.#{name} ran ZERO cases - a renamed " \
                   "section or an emptied fixture must fail loudly"

      unless generated?(name)
        # The one line every runner prints for an inert section.
        puts "feature.#{name}: inert (this SDK does not generate the feature)"
        next
      end

      if name == "binary"
        run_binary_section(cases, failed)
        next
      end

      by_key = {}
      pairs = {}
      action = usable_action
      alt = usable_alt
      [action, alt].compact.each { |found| by_key[found[0]["key"]] = found[0] }

      acts = acts_on([name])
      acted_on = (acts["ops"] + acts["methods"]).flatten
      usable = acting_ops(name)
      if usable.empty? && !acted_on.empty?
        puts "feature.#{name}: inert (this SDK has no usable operation " \
             "the feature acts on: #{acted_on.join(', ')}#{', by page number' if acts['numbered']}" \
             "#{', answered with the records alone' if acts['whole']})"
        next
      end

      probe = build_client({})
      ran = 0
      cases.each do |raw|
        unmet = required_lacking(probe, raw)
        unless unmet.nil?
          puts "skip \"#{raw['name']}\": needs #{unmet}, which this SDK does not have"
          next
        end
        need = tokens_used(raw)
        features = [name, *features_of(raw)]
        ops = acting_ops(*features)
        ops.each { |o| by_key[o["key"]] = o }
        if need > ops.length
          puts "skip \"#{raw['name']}\": needs #{need} operation(s) its features act on, " \
               "this SDK offers #{ops.length}"
          next
        end

        cached = features.include?("cache")
        pair = nil
        roles = JSON.generate(raw).scan(/#(?:READ|WRITE|ITEM|OTHER)\b/)
        unless roles.empty?
          pairs[cached] = usable_pair(cached) unless pairs.key?(cached)
          pair = pairs[cached]
          if pair.nil?
            puts "skip \"#{raw['name']}\": needs a read and a write of one entity" \
                 "#{' that drops it from a cache' if cached}, this SDK offers none"
            next
          end
        end
        item = pair && pair["item"]
        other = roles.include?("#OTHER") ? usable_other(pair, acts_on(features), cached) : nil
        [*pair&.values, other].compact.each { |o| by_key[o["key"]] = o }
        schemes = scheme_tokens(probe, raw["format"])
        lacking = ([["#ITEM", item], ["#OTHER", other], ["#ACTION", action], ["#ACTNAME", action],
                    ["#ALT", alt], ["#ACCEPT", alt]] + SCHEME_TOKENS.map { |tok| [tok, schemes[tok]] }).find do |tok, op|
          op.nil? && JSON.generate(raw).match?(/#{tok}\b/)
        end
        unless lacking.nil?
          puts "skip \"#{raw['name']}\": needs #{lacking[0]}, which this SDK cannot drive"
          next
        end
        credential, unslotted = credential_options(probe, raw["credential"], schemes)
        unless unslotted.nil?
          puts "skip \"#{raw['name']}\": needs #{unslotted}, which this SDK cannot drive"
          next
        end
        raw = raw.merge("options" => (raw["options"] || {}).merge(credential))

        missing = missing_feature(raw, have)
        unless missing.nil?
          puts "skip \"#{raw['name']}\": needs the #{missing} feature, " \
               "which this SDK does not generate"
          next
        end
        off = missing_option(raw)
        unless off.nil?
          puts "skip \"#{raw['name']}\": needs the #{off} option, which this SDK does not have"
          next
        end

        tokens = {}
        need.times { |i| tokens["#OP#{i + 1}"] = ops[i]["key"] }
        unless pair.nil?
          tokens["#READ"] = pair["read"]["key"]
          tokens["#WRITE"] = pair["write"]["key"]
          tokens["#ITEM"] = item["key"] unless item.nil?
          tokens["#OTHER"] = other["key"] unless other.nil?
        end
        tokens["#ACTION"], tokens["#ACTNAME"] = action[0]["key"], action[1] unless action.nil?
        tokens["#ALT"], tokens["#ACCEPT"] = alt[0]["key"], alt[1] unless alt.nil?
        tokens.merge!(schemes)
        kase = resolve(translated(raw), tokens)
        label = kase["name"].to_s
        ran += 1

        # Every failing case is reported, not only the first.
        begin
          run_case(kase, by_key, name)
        rescue Minitest::Assertion, StandardError => e
          failed << (e.message.start_with?(label) ? e.message : "#{label}: #{e.message}")
        end
      end

      # A section whose every case composes a feature this SDK does not
      # generate is inert, as one naming such a feature is.
      absent = ran.zero? ? cases.map { |c| missing_feature(c, have) } : []
      if !absent.empty? && absent.none?(&:nil?)
        puts "feature.#{name}: inert (every case needs a feature this SDK does not generate: " \
             "#{absent.uniq.sort.join(', ')})"
        next
      end
      if ran.zero?
        inert("feature.#{name}")
        next
      end

      # Say how many ran. A partial run is legitimate (an SDK with one
      # operation skips the cases needing two) but it should be visible
      # rather than inferred from a green tick.
      puts "feature.#{name}: ran #{ran} of #{cases.length} case(s) " \
           "against #{usable.length} operation(s)"
    end

    assert failed.empty?,
           "#{failed.length} feature corpus case(s) failed:\n  #{failed.join("\n  ")}"
  end

  def test_corpus_carries_an_option_section
    if corpus["option"].nil?
      skip("this project's test.json has no `option` section - re-scaffold the " \
           "project with the current create-sdkgen to add it")
    end
  end

  # A case needing an option this SDK does not have (#WAS, #RETIRED,
  # #REQUIRED) skips by name, and a section whose every case does is inert.
  def test_option_corpus
    sections = corpus["option"] || {}
    return if sections.empty?

    failed = []
    options = option_tokens
    probe = build_client({})
    sections.keys.sort.each do |name|
      section = sections[name] || {}
      cases = ((section["basic"] || {})["set"]) || []
      refute_empty cases, "corpus section option.#{name} ran ZERO cases"

      ran = 0
      lacking = []
      have = {}
      cases.each do |raw|
        text = JSON.generate(raw)
        need = tokens_used(raw)
        unmet = required_lacking(probe, raw)
        unless unmet.nil?
          puts "skip \"#{raw['name']}\": needs #{unmet}, which this SDK does not have"
          next
        end
        absent = %w[#WAS #NOW #RETIRED #REQUIRED].find { |tok| !options.key?(tok) && text.match?(/#{tok}\b/) }
        unless absent.nil?
          puts "skip \"#{raw['name']}\": needs #{absent}, which this SDK does not have"
          lacking << absent
          next
        end
        schemes = scheme_tokens(probe, raw["format"])
        unschemed = SCHEME_TOKENS.find { |tok| !schemes.key?(tok) && text.match?(/#{tok}\b/) }
        credential, unslotted = credential_options(probe, raw["credential"], schemes)
        undriven = unschemed || unslotted
        unless undriven.nil?
          puts "skip \"#{raw['name']}\": needs #{undriven}, which this SDK cannot drive"
          next
        end
        raw = raw.merge("options" => (raw["options"] || {}).merge(credential))
        ops = acting_ops(*features_of(raw))
        if need > ops.length
          puts "skip \"#{raw['name']}\": needs #{need} operation(s) its features act on, " \
               "this SDK offers #{ops.length}"
          next
        end
        missing = missing_feature(raw, have)
        unless missing.nil?
          puts "skip \"#{raw['name']}\": needs the #{missing} feature, " \
               "which this SDK does not generate"
          next
        end
        off = missing_option(raw)
        unless off.nil?
          puts "skip \"#{raw['name']}\": needs the #{off} option, which this SDK does not have"
          next
        end

        tokens = options.merge(schemes)
        need.times { |i| tokens["#OP#{i + 1}"] = ops[i]["key"] }
        kase = resolve(translated(raw), tokens)
        label = kase["name"].to_s
        ran += 1
        begin
          run_case(kase, ops.to_h { |o| [o["key"], o] })
        rescue Minitest::Assertion, StandardError => e
          failed << (e.message.start_with?(label) ? e.message : "#{label}: #{e.message}")
        end
      end

      if ran.zero? && lacking.length == cases.length
        puts "option.#{name}: inert (every case needs an option this SDK does not have: " \
             "#{lacking.uniq.sort.join(', ')})"
        next
      end
      if ran.zero?
        inert("option.#{name}")
        next
      end
      puts "option.#{name}: ran #{ran} of #{cases.length} case(s)"
    end

    assert failed.empty?,
           "#{failed.length} option corpus case(s) failed:\n  #{failed.join("\n  ")}"
  end
end
