# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

require "minitest/autorun"
require "uri"
require_relative "../ProjectName_sdk"
require_relative "runner"

class ConstructionTest < Minitest::Test
  RUNNER = ProjectNameTestRunner

  # The options the first scheme of this SDK reads its credential from.
  FIRST = (ProjectNameConfig.shared_config["schemes"] || [])[0]
  BOUND = RUNNER.slot_ids(FIRST).first(2)

  CONFIG = {
    "main" => { "name" => "Probe" },
    "feature" => { "secrets" => {}, "test" => {} },
    "options" => RUNNER.at_path({
      "base" => "https://{region}.api.example.test",
      "server" => { "variable" => { "region" => "eu" } },
    }),
    "servers" => [
      { "name" => "production", "url" => "https://{region}.api.example.test",
        "variables" => { "region" => "eu" } },
      { "name" => "sandbox", "url" => "https://sandbox.example.test" },
    ],
    "credential" => BOUND.map { |id| ProjectNameUtilities::OPTION[id]["path"] },
  }.freeze

  # The config's options where the generator sets them.
  CONFIGURED = RUNNER.at_home(ProjectNameConfig.shared_config["options"] || {})

  # Whether the config itself sets a credential the first scheme reads.
  KEYED = RUNNER.slot_ids(FIRST).first(1).any? do |id|
    val = RUNNER.walk(CONFIGURED, id)
    val.is_a?(String) && !val.empty?
  end

  OFF = { "active" => false }.freeze

  # Options holding a value at each of these paths.
  def holding(paths, value)
    paths.each_with_object({}) { |path, opts| RUNNER.place(opts, path, value) }
  end

  def construct(options)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => RUNNER.at_path(options), "config" => CONFIG }, nil)
    ctx.client = client
    ctx.utility = utility
    RUNNER.at_home(utility.make_options.call(ctx))
  end

  def refused(options, code, *words)
    err = assert_raises(ProjectNameError) { construct(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def test_construction_refuses_a_client_with_no_credential
    skip("this SDK declares no scheme, so no credential is required") if BOUND.empty?
    named = CONFIG["credential"].join(" and ")
    refused({}, "auth_required", "set the #{named} option", "set #{RUNNER.path_of("auth.active")} to false")
    if 1 < BOUND.length
      last = "the #{CONFIG["credential"][-1]} option"
      refused(holding(CONFIG["credential"][0...-1], "k1"), "auth_required", last)
      refused(holding(CONFIG["credential"][0...-1], "k1").merge(holding(CONFIG["credential"][-1..], "")),
        "auth_required", last)
    end
    refused({ "feature" => { "secrets" => { "active" => false } } }, "auth_required")
  end

  def test_construction_exemptions
    [
      RUNNER.credential("k1", "s1"),
      { "auth" => OFF },
      { "test" => { "active" => true } },
      { "feature" => { "test" => { "active" => true } } },
      { "feature" => { "secrets" => { "active" => true } } },
    ].each { |options| assert_kind_of Hash, construct(options) }
  end

  def test_construction_names_a_server
    [
      [{ "server" => { "name" => "sandbox" } }, "https://sandbox.example.test"],
      [{ "server" => { "name" => "production" } }, "https://eu.api.example.test"],
      [{ "server" => { "name" => "sandbox" }, "base" => "http://localhost:9000" }, "http://localhost:9000"],
      [{}, "https://eu.api.example.test"],
      [{ "server" => { "variable" => { "region" => "us" } } }, "https://us.api.example.test"],
    ].each do |options, base|
      assert_equal base, construct(options.merge("auth" => OFF))["base"], options.inspect
    end
    refused({ "auth" => OFF, "server" => { "name" => "prod" } }, "server_unknown", "'prod'", "production, sandbox")
    refused({ "auth" => OFF, "server" => { "name" => "prod" }, "test" => { "active" => true } }, "server_unknown")
  end

  def test_construction_refuses_an_unfillable_server_variable
    refused({ "auth" => OFF, "server" => { "variable" => { "region" => "" } } }, "server_var_required",
      "the server variable 'region' is required", "https://{region}.api.example.test")
    assert_equal "https://test-region.api.example.test",
      construct({ "server" => { "variable" => { "region" => "" } }, "test" => { "active" => true } })["base"]
  end

  def test_construction_refuses_an_invalid_option
    refused({ "auth" => OFF, "base" => { "zz" => "ZZVALUE1" } }, "options_invalid", "base", "ZZVALUE1")
    # The value is a credential where the SDK takes one, else a value to clean.
    keys = RUNNER.credential("ZZSECRET1", "s1")
    keys = { "clean" => { "values" => ["ZZSECRET1"] } } if keys.empty?
    err = assert_raises(ProjectNameError) do
      construct(keys.merge("base" => { "zz" => "ZZSECRET1" }))
    end
    assert_equal "options_invalid", err.code, err.message
    refute_includes err.message + err.full_message, "ZZSECRET1"
  end

  class Carrier
    def get_name
      "nosuch"
    end
  end

  def test_construction_refuses_a_feature_the_sdk_does_not_generate
    on = { "active" => true }
    refused({ "auth" => OFF, "feature" => { "nosuch" => on } }, "feature_unknown",
      "no feature is named 'nosuch'", "the SDK generates secrets, test")
    refused({ "auth" => OFF, "feature" => [on.merge("name" => "nosuch")] }, "feature_unknown", "'nosuch'")
    refused({ "feature" => { "nosuch" => on, "secrets" => on } }, "feature_unknown", "'nosuch'")
    refused({ "auth" => OFF, "clean" => { "values" => ["nosuch"] }, "feature" => { "nosuch" => on } },
      "feature_unknown", "no feature is named '[redacted]'")
    assert_kind_of Hash, construct({ "auth" => OFF, "feature" => { "nosuch" => { "active" => false } } })
    assert_kind_of Hash, construct({ "auth" => OFF, "feature" => { "nosuch" => {} } })
    carried = { "auth" => OFF, "feature" => { "nosuch" => on }, "extend" => [Carrier.new] }
    if ProjectNameUtilities::OPTION["extend"]["retired"].nil?
      assert_kind_of Hash, construct(carried)
    else
      refused(carried, "option_retired", "the extend option is retired")
    end
  end

  # A base of its own, so the client takes the first scheme, not a server's.
  KEYLESS_BASE = "https://keyless.example.test"

  # A client built with no credential, outside test mode, as this SDK's config
  # describes it: created, with its one request carrying none, unless the
  # project requires the credential, when construction is refused.
  def test_construction_keyless
    config = ProjectNameConfig.shared_config
    options = CONFIGURED
    scheme = (config["schemes"] || [])[0] || {}
    credential = scheme["credential"].is_a?(Array) ? scheme["credential"] : (config["credential"] || [])
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : (options["auth"] || {})
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if "hmac" == scheme["kind"]
    skip("keyless: skipped, this SDK's config sets a credential") if KEYED

    sent = []
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      sent << { url: fullurl, headers: given.to_h { |k, v| [k.to_s.downcase, v.to_s] } }
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    opts = { "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }

    unless credential.empty?
      err = assert_raises(ProjectNameError) { ProjectNameSDK.new(RUNNER.at_path(opts)) }
      assert_equal "auth_required", err.code, err.message
      (credential + ["set #{RUNNER.path_of("auth.active")} to false"]).each { |name| assert_includes err.message, name }
      assert_empty sent, "a refused client sent a request"
      puts "keyless: refused without #{credential.join(", ")}"
      return
    end

    res = ProjectNameSDK.new(RUNNER.at_path(opts)).direct({ "path" => "/keyless", "method" => "GET" })
    assert_equal true, res["ok"], "the request failed: #{res["err"].inspect}"
    assert_equal 1, sent.length, "one request"

    seen = sent[0].inspect
    name = auth["name"].is_a?(String) ? auth["name"] : ""
    where = auth["in"].is_a?(String) && !auth["in"].empty? ? auth["in"] : "header"
    ["authorization", "cookie", "header" == where ? name.downcase : ""].each do |header|
      refute sent[0][:headers].key?(header), "#{header} was sent: #{seen}"
    end
    refute(sent[0][:headers].values.any? { |v| v =~ /\A(basic|bearer)\b/i }, "a credential header was sent: #{seen}")
    if "query" == where && !name.empty?
      query = URI.decode_www_form(URI.parse(sent[0][:url]).query || "").map(&:first)
      refute_includes query, name, "the credential parameter was sent: #{seen}"
    end
    puts "keyless: sent 1 request, no credential"
  end

  # The keyless client's request answered 401, through the steps an operation
  # takes from its point to its response: the error names the options the
  # scheme takes that the client has not set, and only those. With auth
  # switched off it says that, and with a credential it reads as it always has.
  def test_construction_keyless_401
    config = ProjectNameConfig.shared_config
    options = CONFIGURED
    scheme = (config["schemes"] || [])[0] || {}
    credential = scheme["credential"].is_a?(Array) ? scheme["credential"] : (config["credential"] || [])
    needs = scheme["needs"].is_a?(Array) ? scheme["needs"] : (config["needs"] || [])
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if "hmac" == scheme["kind"]
    skip("keyless: skipped, this SDK's config sets a credential") if KEYED

    # What the transport was given last, by lower-cased name.
    given = {}
    fetcher = lambda do |_ctx, _fullurl, fetchdef|
      given = ((fetchdef || {})["headers"] || {}).to_h { |k, v| [k.to_s.downcase, v.to_s] }
      [{ "status" => 401, "statusText" => "Unauthorized", "headers" => { "content-type" => "application/json" },
         "json" => -> { {} }, "body" => "{}" }, nil]
    end
    point = { "parts" => [], "args" => { "params" => [] }, "params" => [], "alias" => {}, "transform" => {} }

    answer = lambda do |set|
      client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }.merge(set)))
      utility = client.get_utility
      ctx = utility.make_context.call({ "opname" => "list", "point" => point }, client.get_root_ctx)
      [utility.make_spec, utility.make_request, utility.make_response].each do |step|
        _, err = step.call(ctx)
        raise err unless err.nil?
      end
      err = ctx.result&.err
      assert_equal "request_status", err.respond_to?(:code) ? err.code : nil, err.to_s
      assert_equal 401, ctx.result.status
      err.to_s
    end

    bare = "request: 401: Unauthorized"
    named = needs.join(" and ")
    unset = ->(names) { ": the #{names.join(" and ")} #{1 < names.length ? "options are" : "option is"} not set" }
    if credential.empty?
      assert_equal(needs.empty? ? bare : bare + unset.call(needs), answer.call({}))
      puts "keyless: 401 names #{needs.empty? ? "no option" : named}"
      if 1 < needs.length
        assert_equal(bare + unset.call(needs.take(1)), answer.call(holding(needs.drop(1), "k1")))
        puts "keyless: 401 with #{needs.drop(1).join(" and ")} set names #{needs.first}"
      end
    end
    unless needs.empty?
      assert_equal "#{bare}: auth is switched off for this client", answer.call({ "auth" => OFF })
      puts "keyless: 401 with auth off says so"
    end
    keyed = answer.call(needs.empty? ? RUNNER.credential("k1") : holding(needs, "k1"))
    assert_equal bare, keyed
    puts "keyless: 401 with a credential reads #{keyed}"
    return unless credential.empty?

    # The caller's own header under the scheme's name, its first letter upper
    # case: where it went out, the refusal names no option.
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : (options["auth"] || {})
    # The config omits the name where it is the default.
    lower = auth["name"].is_a?(String) ? auth["name"].downcase : (needs.empty? ? "" : "authorization")
    where = auth["in"].is_a?(String) && !auth["in"].empty? ? auth["in"] : "header"
    if "header" != where || lower.empty?
      puts "keyless: 401 with the caller's own header: none, the scheme places no header"
      return
    end
    own = lower[0].upcase + lower[1..]
    sent = read = removed = 0
    [{}, { "auth" => OFF }].each do |off|
      said = answer.call({ "headers" => { own => "OWN01" } }.merge(off))
      if "OWN01" == given[lower]
        sent += 1
        assert_equal bare, said, "#{own} went out, yet the refusal reads: #{said}"
        read += 1
      else
        removed += 1
        assert(needs.empty? || said.start_with?("#{bare}: "), said)
      end
    end
    puts "keyless: 401 with the caller's own header: sent #{sent}, bare #{read}" \
      "#{removed.positive? ? ", removed #{removed}" : ""}"
  end

  # A client that records each request it sends, by its URL and the probe
  # headers it carries.
  def probe_client(sent)
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      sent << [fullurl.to_s,
        given.keys.map { |k| k.to_s.downcase }.select { |k| k.start_with?("x-probe-") }.sort]
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    # A base of the client's own: a write into the constant would move the
    # expected URL with it.
    client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE.dup, "auth" => OFF,
      "headers" => { "x-probe-a" => "1" }, "utility" => { "fetcher" => fetcher } }))
    url = "https://keyless.example.test/probe"
    call = lambda do
      assert_equal true, client.direct({ "path" => "/probe", "method" => "GET" })["ok"]
      assert_equal [url, ["x-probe-a"]], sent.last, "a write reached the request"
    end
    [client, call]
  end

  # The client's options are a copy made on each read, and its root
  # context's a copy of its own: a write into either, a string's included,
  # changes no request, and neither takes another map.
  def test_construction_the_options_take_no_write
    sent = []
    client, call = probe_client(sent)
    call.call
    ProjectNameStruct.getpath(client.options, RUNNER.path_of("headers"))["x-probe-b"] = "2"
    ProjectNameStruct.getpath(client.options, RUNNER.path_of("base")) << "/x"
    call.call
    assert_nil ProjectNameStruct.getpath(client.options, RUNNER.path_of("headers"))["x-probe-b"],
      "a write stayed in the client options"
    assert_raises(NoMethodError) { client.options = RUNNER.at_path({ "headers" => { "x-probe-c" => "3" } }) }
    root = client.get_root_ctx
    ProjectNameStruct.getpath(root.options, RUNNER.path_of("headers"))["x-probe-d"] = "4"
    ProjectNameStruct.getpath(root.options, RUNNER.path_of("base")) << "/y"
    call.call
    refused = assert_raises(FrozenError) { root.options = RUNNER.at_path({ "headers" => { "x-probe-e" => "5" } }) }
    assert_includes refused.message, "fixed at construction"
    call.call
  end

  # The client reads its options once, from a map of its own that options
  # copies: a write into the copy, at any depth or into a string, changes no
  # request.
  def test_construction_a_write_into_the_options_changes_no_request
    sent = []
    client, call = probe_client(sent)
    call.call
    copy = client.options
    ProjectNameStruct.getpath(copy, RUNNER.path_of("headers"))["x-probe-b"] = "2"
    ProjectNameStruct.getpath(copy, RUNNER.path_of("base")) << "/written"
    call.call
    *up, key = RUNNER.path_of("base").split(".")
    (up.empty? ? copy : ProjectNameStruct.getpath(copy, up.join(".")))[key] = "https://written.example.test"
    call.call
    assert_equal 3, sent.length
    held = ProjectNameStruct.getpath(client.options, RUNNER.path_of("headers")) || {}
    assert_equal ["x-probe-a"], held.keys.select { |k| k.to_s.start_with?("x-probe-") }
    assert_equal "https://keyless.example.test", ProjectNameStruct.getpath(client.options, RUNNER.path_of("base"))
  end


  # The options make_options returns for these, at this SDK's paths.
  def made(options)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => options, "config" => CONFIG }, nil)
    ctx.client = client
    ctx.utility = utility
    utility.make_options.call(ctx)
  end

  def placed(path, value)
    {}.tap { |opts| RUNNER.place(opts, path, value) }
  end

  def refusal(options)
    err = assert_raises(ProjectNameError) { made(options) }
    [err.code, err.message]
  end

  # The cases a constructor refuses before it validates anything: an option set
  # where it was set before 5.0.0, a value of the type it had, and a retired one.
  def moved_cases
    taken = Hash.new { |h, k| h[k] = [] }
    ProjectNameUtilities::OPTION.each_value do |entry|
      (entry["was"] || []).each { |was| taken[was] << entry["path"] } if entry["active"] == true
    end
    taken.sort.map do |was, paths|
      [placed(was, "sample"), "option_moved", was, "has moved: set #{paths.sort.join(" or ")} instead"]
    end
  end

  # The form a value had, as the option's record writes it.
  def literal(text)
    return nil if text == "null"
    return text.to_i if text.match?(/\A-?\d+\z/)
    %w[' "].include?(text[0]) ? text[1...-1] : text
  end

  SAMPLES = { "string" => "prod", "map" => { "region" => "eu" } }.freeze

  def earlier_cases
    ProjectNameUtilities::OPTION.each_value.filter_map do |entry|
      earlier = entry["earlier"]
      next unless entry["active"] == true && earlier.is_a?(Hash)
      value = if earlier["code"] == "option_retyped"
                literal(earlier["text"].split(" in place of ").last)
              else
                SAMPLES[earlier["from"]]
              end
      [placed(earlier["at"], value), earlier["code"], earlier["at"], earlier["text"]]
    end
  end

  def retired_cases
    ProjectNameUtilities::OPTION.each_value.filter_map do |entry|
      next unless entry["retired"].is_a?(String)
      [placed(entry["path"], true), "option_retired", entry["path"], "is retired: #{entry["retired"]}"]
    end
  end

  # A credential no scheme reads, at its path or at a former path that only
  # such options list, the first of them in the table giving the reason.
  def unused_cases
    listed = ProjectNameUtilities::OPTION.each_value.select { |entry| entry["active"] == true }
      .flat_map { |entry| entry["was"] || [] }
    cases = {}
    ProjectNameUtilities::OPTION.each_value.sort_by { |entry| entry["slot"].to_i }.each do |entry|
      next unless entry["unused"].is_a?(String)
      [entry["path"], *(entry["was"] || [])].each do |at|
        next if listed.include?(at) || cases.key?(at)
        cases[at] = [placed(at, "sample"), "option_unused", at, "is not used: #{entry["unused"]}"]
      end
    end
    cases.values
  end

  def check(cases)
    failed = cases.filter_map do |options, code, at, text|
      got, message = refusal(options.key?("auth") ? options : options.merge("auth" => OFF))
      words = ": the #{at} option #{text}"
      next if code == got && message.end_with?(words)
      "#{options.inspect}: wanted #{code} ending #{words.inspect}, got #{got}: #{message}"
    end
    assert_empty failed, failed.join("\n")
  end

  def test_construction_refuses_an_option_at_a_key_it_has_left
    cases = moved_cases + earlier_cases.select { |c| c[1] == "option_moved" }
    refute_empty cases, "this SDK's table moves no option"
    check(cases)
    twice = cases.count { |c| c[3].include?(" or ") }
    puts "moved: refused #{cases.length} key(s), #{twice} naming more than one option"
  end

  def test_construction_refuses_a_value_of_the_type_an_option_had
    cases = earlier_cases.select { |c| c[1] == "option_retyped" }
    refute_empty cases, "this SDK's table retypes no option"
    forms = cases.map { |c| RUNNER.walk(c[0], c[2]).class }.uniq
    assert_includes forms, String, forms.inspect
    assert_includes forms, NilClass, forms.inspect
    check(cases)
    puts "retyped: refused #{cases.length} value(s)"
  end

  def test_construction_refuses_a_retired_option
    cases = retired_cases
    refute_empty cases, "this SDK's table retires no option"
    check(cases)
    puts "retired: refused #{cases.length} option(s)"
  end

  def test_construction_refuses_a_credential_no_scheme_reads
    cases = unused_cases
    # A path an active option lists is refused as moved, though an unused
    # option sits at it.
    moved = moved_cases.to_h { |c| [c[2], c] }
    taken = ProjectNameUtilities::OPTION.each_value
      .select { |entry| entry["unused"].is_a?(String) && moved.key?(entry["path"]) }
      .map { |entry| moved[entry["path"]] }
    skip "this SDK reads every credential its table holds" if cases.empty? && taken.empty?
    check(cases + taken)
    puts "unused: refused #{cases.length} key(s), #{taken.length} an active option took over"
  end

  # Given several keys it refuses, the constructor names the deepest, and of
  # keys as deep, the first in the option table.
  def test_construction_refuses_the_deepest_key_first
    moved = moved_cases.to_h { |c| [c[2], c] }
    retired = retired_cases.to_h { |c| [c[2], c] }
    assert(moved.key?("prefix") && moved.key?("suffix") && retired.key?("auth.basic"),
      (moved.keys + retired.keys).sort.inspect)
    code, message = refusal({ "prefix" => "x", "auth" => { "basic" => true } })
    assert_equal "option_retired", code, message
    assert message.end_with?(": the auth.basic option #{retired["auth.basic"][3]}"), message
    slot = {}
    ProjectNameUtilities::OPTION.each_value do |entry|
      slot[entry["path"]] = entry["slot"] if entry["retired"].is_a?(String)
      (entry["was"] || []).each { |was| slot[was] = entry["slot"] } if entry["active"] == true
    end
    # A shallow key early in the table and a deeper one after it: the first in
    # the table alone would name the shallow one.
    cases = (moved_cases + retired_cases).sort_by { |c| slot[c[2]] }
    shallow = cases.find { |c| !c[2].include?(".") }
    deep = cases.find do |c|
      c[2].include?(".") && slot[c[2]] > slot[shallow[2]] && c[2].split(".")[0] != shallow[2]
    end
    refute_nil deep, cases.map { |c| c[2] }.inspect
    code, message = refusal(shallow[0].merge(deep[0]))
    assert_equal deep[1], code, message
    assert message.end_with?(": the #{deep[2]} option #{deep[3]}"), message
    first = %w[prefix suffix].min_by { |was| slot[was] }
    code, message = refusal({ "auth" => OFF, "suffix" => "y", "prefix" => "x" })
    assert_equal "option_moved", code, message
    assert message.end_with?(": the #{first} option #{moved[first][3]}"), message
  end

  def test_construction_test_active_puts_the_client_in_test_mode
    out = made({ "test" => { "active" => true } })
    assert_equal true, RUNNER.walk(out, ProjectNameUtilities::OPTION["test.active"]["path"])
    assert_equal true, RUNNER.walk(out, "feature.test.active"), out["feature"].inspect
    client = ProjectNameSDK.new(RUNNER.at_path({ "test" => { "active" => true } }))
    assert_equal true, RUNNER.walk(client.options, "feature.test.active")
  end

  def test_construction_a_list_replaces_its_default_whole
    entry = ProjectNameUtilities::OPTION["clean.keys"]
    assert entry["default"].is_a?(Array) && 1 < entry["default"].length, entry["default"].inspect
    assert_equal ["zzkey"], RUNNER.walk(made({ "auth" => OFF, "clean" => placed("keys", ["zzkey"]) }), entry["path"])
    assert_equal entry["default"], RUNNER.walk(made({ "auth" => OFF }), entry["path"])
  end

  # What one request of a client of these options carried: its URL and headers.
  def sent(options)
    seen = []
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      seen << { url: fullurl, headers: given.to_h { |k, v| [k.to_s.downcase, v.to_s] } }
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    client = ProjectNameSDK.new(RUNNER.at_path(options.merge("base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher })))
    res = client.direct({ "path" => "/probe", "method" => "GET" })
    assert_equal true, res["ok"], "the request failed: #{res["err"].inspect}"
    seen[0]
  end

  # Each scheme of this SDK reads its credential from the options its kind
  # binds, wherever this SDK sets them, and switching auth off sends none.
  def test_construction_a_credential_goes_through_its_scheme
    schemes = (ProjectNameConfig.shared_config["schemes"] || []).select { |s| %w[apikey bearer basic].include?(s["kind"]) }
    skip("this SDK declares no scheme that places a credential") if schemes.empty?
    schemes.each do |scheme|
      keys = RUNNER.credential("ZZKEY01", "ZZPASS01", scheme)
      refute_empty keys, scheme.inspect
      given = scheme["name"].to_s.empty? ? keys : keys.merge("auth" => { "scheme" => scheme["name"] })
      wire = sent(given)
      seen = wire.inspect
      if scheme["kind"] == "basic"
        pair = ["ZZKEY01:ZZPASS01"].pack("m0")
        assert(wire[:headers].values.any? { |v| v.include?(pair) }, seen)
      else
        assert_includes seen, "ZZKEY01"
      end
      off = sent(keys.merge("auth" => OFF)).inspect
      refute_includes off, "ZZKEY01"
      refute_includes off, "ZZPASS01"
      puts "credential: #{scheme["kind"]} through #{keys.keys.join(", ")}, none with auth off"
    end
  end
end
