# ProjectName SDK construction test
#
# A client at construction: make_options over a config that declares a
# credential, its servers and its features, and over the option keys this
# SDK's own table moves, retypes, retires or does not use.

require "minitest/autorun"
require "json"
require "uri"
require_relative "../ProjectName_sdk"
require_relative "runner"

class ConstructionTest < Minitest::Test
  RUNNER = ProjectNameTestRunner

  # A base of its own, so the client takes the first scheme, not a server's.
  KEYLESS_BASE = "https://keyless.example.test"

  OFF = { "active" => false }.freeze

  ENTRIES = ProjectNameUtilities::OPTION.values.sort_by { |entry| entry["slot"].to_i }.freeze

  # The text a masked value reads as: the table's default, else the spec's.
  MASK = ProjectNameUtilities::OPTION["clean.mask"]["default"] ||
    RUNNER.walk(ProjectNameSchema::OPTSPEC, ProjectNameUtilities::OPTION["clean.mask"]["path"])

  # The options the first scheme of this SDK reads its credential from.
  BOUND = RUNNER.slot_ids((ProjectNameConfig.shared_config["schemes"] || [])[0]).first(2)

  # The sets of schemes a client chooses between, and the first.
  SETS = ProjectNameConfig.shared_config["sets"] || []
  FIRST = SETS[0]

  def self.id_path(id)
    entry = ProjectNameUtilities::OPTION[id]
    entry.nil? ? id : entry["path"]
  end

  def self.listed(*found)
    found.find { |each| each.is_a?(Array) } || []
  end

  # What the first set is refused without, the options that set it, and
  # whether a scheme of it signs, by path.
  SCHEME0 = (ProjectNameConfig.shared_config["schemes"] || [])[0] || {}
  FIRST_REQUIRED = FIRST.nil? ? listed(SCHEME0["credential"], ProjectNameConfig.shared_config["credential"]) :
    (FIRST["credential"] || []).map { |id| id_path(id) }
  FIRST_NEEDS = FIRST.nil? ? listed(SCHEME0["needs"], ProjectNameConfig.shared_config["needs"]) :
    (FIRST["option"] || []).map { |id| id_path(id) }
  FIRST_SIGNS = (FIRST.nil? ? (ProjectNameConfig.shared_config["schemes"] || []).first(1) : (FIRST["scheme"] || []))
    .any? { |s| "hmac" == s["kind"] }

  # The first of the servers the tests declare, by the name this SDK's own has
  # where it requires one.
  NAMED = ProjectNameUtilities::OPTION["server.name"]["example"] || "production"

  CONFIG = {
    "main" => { "name" => "Probe" },
    "feature" => { "secrets" => {}, "test" => {} },
    "options" => RUNNER.at_path({
      "base" => "https://{region}.api.example.test",
      "server" => { "variable" => { "region" => "eu" } },
    }),
    "servers" => [
      { "name" => NAMED, "url" => "https://{region}.api.example.test",
        "variables" => { "region" => "eu" } },
      { "name" => "sandbox", "url" => "https://sandbox.example.test" },
    ],
    "credential" => BOUND.map { |id| ProjectNameUtilities::OPTION[id]["path"] },
  }.freeze

  # The same with station generated beside secrets.
  STATIONED = CONFIG.merge("feature" => CONFIG["feature"].merge("station" => {})).freeze

  # The config's options where the generator sets them.
  CONFIGURED = RUNNER.at_home(ProjectNameConfig.shared_config["options"] || {})

  # Whether the config itself sets a credential the first set reads.
  KEYED = (FIRST.nil? ? BOUND : RUNNER.set_ids(FIRST)).first(1).any? do |id|
    val = RUNNER.walk(CONFIGURED, id)
    val.is_a?(String) && !val.empty?
  end

  # The active feature that resolves the credential, in these options.
  def resolver(options)
    %w[secrets station].find { |name| true == RUNNER.walk(options, RUNNER.path_of("feature.#{name}.active")) }
  end

  # A config that starts such a feature leaves the keyless tests nothing to prove.
  def skip_resolved
    name = resolver(ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE, "auth" => OFF })).options)
    skip("keyless: skipped, the #{name} feature resolves the credential") unless name.nil?
  end

  # Options holding a value at each of these paths.
  def holding(paths, value)
    paths.each_with_object({}) { |path, opts| RUNNER.place(opts, path, value) }
  end

  def placed(path, value)
    {}.tap { |opts| RUNNER.place(opts, path, value) }
  end

  # A header name in lower case, and with its first letter upper case.
  def spellings(name)
    [name.downcase, name.capitalize]
  end

  # Each header of a request, by lower-cased name, a name spelled twice joined.
  def lowered(fetchdef)
    ((fetchdef || {})["headers"] || {}).group_by { |key, _| key.to_s.downcase }
      .transform_values { |found| found.map { |_, value| value.to_s }.join(", ") }
  end

  def where_of(scheme)
    (scheme["auth"] || {})["in"] || "header"
  end

  # The config omits the name where it is the default.
  def name_of(scheme)
    ((scheme["auth"] || {})["name"] || "Authorization").to_s
  end

  def scheme_at(where, name)
    { "auth" => { "in" => where, "name" => name } }
  end

  # The options that set a value under a scheme's name for every call: a header
  # or a cookie, in each spelling of the header, or a parameter's default.
  def ways(scheme, value)
    where, name = where_of(scheme), name_of(scheme)
    return [{ "params" => { name => value } }] if "query" == where
    name, value = "cookie", "theme=dark; #{name}=#{value}" if "cookie" == where
    spellings(name).map { |own| { "headers" => { own => value } } }
  end

  # The options make_options makes of these under a config, each at its path.
  def made(options, config = CONFIG)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => options, "config" => config }, nil)
    ctx.client = client
    ctx.utility = utility
    utility.make_options.call(ctx)
  end

  # The same, given and answered where the generator sets each option. A base or
  # a scheme filled in here would replace the config's.
  def construct(options)
    left = [RUNNER.path_of("base"), RUNNER.path_of("auth.scheme")]
    RUNNER.at_home(made(RUNNER.filled(RUNNER.as_given(options), *left)))
  end

  def refused(options, code, *words)
    err = assert_raises(ProjectNameError) { construct(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def test_construction_refuses_a_client_with_no_credential
    skip("this SDK declares no scheme, so no credential is required") if BOUND.empty?
    paths = CONFIG["credential"]
    refused({}, "auth_required", "set the #{paths.join(" and ")} option",
      "set #{RUNNER.path_of("auth.active")} to false")
    if 1 < paths.length
      last = "the #{paths[-1]} option"
      some = holding(paths[0...-1], "k1")
      refused(some, "auth_required", last)
      RUNNER.place(some, paths[-1], "")
      refused(some, "auth_required", last)
    end
    refused({ "feature" => { "secrets" => { "active" => false } } }, "auth_required")
    refused({ "feature" => { "station" => { "active" => false } } }, "auth_required")
  end

  def test_construction_exemptions
    skip("this SDK declares no scheme, so no credential is required") if BOUND.empty?
    [
      RUNNER.credential("k1", "s1"),
      { "auth" => OFF },
      { "test" => { "active" => true } },
      { "feature" => { "test" => { "active" => true } } },
      { "feature" => { "secrets" => { "active" => true } } },
    ].each { |options| assert_kind_of Hash, construct(options) }
  end

  class Station < ProjectNameBaseFeature
    def initialize
      super
      @name = "station"
    end
  end

  # Station places the credential at the transport, as secrets does: generated,
  # or carried by an extend instance, which is how station adopts a client.
  def test_construction_an_active_station_exempts_it
    skip("this SDK declares no scheme, so no credential is required") if BOUND.empty?
    on = { "active" => true }
    assert_kind_of Hash, made(RUNNER.at_path({ "feature" => { "station" => on } }), STATIONED)
    err = assert_raises(ProjectNameError) { made(RUNNER.at_path({ "feature" => { "station" => OFF } }), STATIONED) }
    assert_equal "auth_required", err.code, err.message
    refused({ "feature" => { "station" => on } }, "feature_unknown", "no feature is named 'station'")
    if ProjectNameUtilities::OPTION["extend"]["retired"].nil?
      assert_kind_of Hash, construct({ "feature" => { "station" => on }, "extend" => [Station.new] })
    end
    assert_equal "station", resolver(RUNNER.at_path({ "feature" => { "station" => on } }))
    assert_nil resolver(RUNNER.at_path({ "feature" => { "station" => OFF } }))
  end

  def test_construction_names_a_server
    [
      [{ "server" => { "name" => "sandbox" } }, "https://sandbox.example.test"],
      [{ "server" => { "name" => NAMED } }, "https://eu.api.example.test"],
      [{ "server" => { "name" => "sandbox" }, "base" => "http://localhost:9000" }, "http://localhost:9000"],
      [{}, "https://eu.api.example.test"],
      [{ "server" => { "variable" => { "region" => "us" } } }, "https://us.api.example.test"],
    ].each do |options, base|
      assert_equal base, construct(options.merge("auth" => OFF))["base"], options.inspect
    end
    refused({ "auth" => OFF, "server" => { "name" => "prod" } }, "server_unknown", "'prod'", "#{NAMED}, sandbox")
    refused({ "auth" => OFF, "server" => { "name" => "prod" }, "test" => { "active" => true } }, "server_unknown")
  end

  def test_construction_refuses_an_unfillable_server_variable
    refused({ "auth" => OFF, "server" => { "variable" => { "region" => "" } } }, "server_var_required",
      "the server variable 'region' is required", "https://{region}.api.example.test")
    assert_equal "https://test-region.api.example.test",
      construct({ "server" => { "variable" => { "region" => "" } }, "test" => { "active" => true } })["base"]
  end

  def test_construction_refuses_an_invalid_option
    refused({ "auth" => OFF, "base" => { "zz" => "ZZVALUE1" } }, "options_invalid",
      RUNNER.path_of("base").split(".").last, "ZZVALUE1")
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
      "feature_unknown", "no feature is named '#{MASK}'")
    assert_kind_of Hash, construct({ "auth" => OFF, "feature" => { "nosuch" => { "active" => false } } })
    assert_kind_of Hash, construct({ "auth" => OFF, "feature" => { "nosuch" => {} } })
    carried = { "auth" => OFF, "feature" => { "nosuch" => on }, "extend" => [Carrier.new] }
    if ProjectNameUtilities::OPTION["extend"]["retired"].nil?
      assert_kind_of Hash, construct(carried)
    else
      refused(carried, "option_retired", "the #{ProjectNameUtilities::OPTION["extend"]["path"]} option is retired")
    end
  end

  # A client built with no credential, outside test mode, as this SDK's config
  # describes it: created, with its one request carrying none, unless the
  # project requires the credential, when construction is refused.
  def test_construction_keyless
    credential = FIRST_REQUIRED
    placing = (FIRST.nil? ? [{ "auth" => CONFIGURED["auth"] || {} }] : (FIRST["scheme"] || []))
      .reject { |s| "hmac" == s["kind"] }
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if FIRST_SIGNS
    skip_resolved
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
    placing.each do |scheme|
      auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : {}
      name = auth["name"].is_a?(String) ? auth["name"] : ""
      where = auth["in"].is_a?(String) && !auth["in"].empty? ? auth["in"] : "header"
      ["authorization", "cookie", "header" == where ? name.downcase : ""].each do |header|
        refute sent[0][:headers].key?(header), "#{header} was sent: #{seen}"
      end
      if "query" == where && !name.empty?
        query = URI.decode_www_form(URI.parse(sent[0][:url]).query || "").map(&:first)
        refute_includes query, name, "the credential parameter was sent: #{seen}"
      end
    end
    refute(sent[0][:headers].values.any? { |v| v =~ /\A(basic|bearer)\b/i }, "a credential header was sent: #{seen}")
    puts "keyless: sent 1 request, no credential"
  end

  # What an unauthorized answer says where the first set lacks these options, and
  # the feature that would place a credential for one of its schemes.
  def unset(names)
    several = 1 < names.length
    listed = several ? "#{names[0...-1].join(", ")} and #{names.last}" : names.first
    feature = ((FIRST || {})["scheme"] || []).reject { |x| x["feature"].nil? }
      .find { |x| RUNNER.slot_ids(x).any? { |id| names.include?(self.class.id_path(id)) } }&.fetch("feature")
    said = ": the #{listed} #{several ? "options are" : "option is"} not set"
    feature.nil? ? said : "#{said}#{several ? ", and" : " and"} the #{feature} feature is not active"
  end

  # The keyless client's request answered 401, through the steps an operation
  # takes from its point to its response: the error names the options the
  # scheme takes that the client has not set, and only those. With auth
  # switched off it says that, and with a credential it reads as it always has.
  def test_construction_keyless_401
    config = ProjectNameConfig.shared_config
    options = CONFIGURED
    credential = FIRST_REQUIRED
    needs = FIRST_NEEDS
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if FIRST_SIGNS
    skip_resolved
    skip("keyless: skipped, this SDK's config sets a credential") if KEYED

    answer = ->(set) { answer401(set)[2] }

    bare = "request: 401: Unauthorized"
    named = needs.join(" and ")
    if credential.empty?
      assert_equal(needs.empty? ? bare : bare + unset(needs), answer.call({}))
      puts "keyless: 401 names #{needs.empty? ? "no option" : named}"
      if 1 < needs.length
        assert_equal(bare + unset(needs.take(1)), answer.call(holding(needs.drop(1), "k1")))
        puts "keyless: 401 with #{needs.drop(1).join(" and ")} set names #{needs.first}"
      end
    end
    unless needs.empty?
      assert_equal "#{bare}: auth is switched off for this client", answer.call({ "auth" => OFF })
      puts "keyless: 401 with auth off says so"
    end
    keys = needs.empty? ? RUNNER.credential("k1") : holding(needs, "k1")
    keyed = answer.call(keys)
    assert_equal bare, keyed
    puts "keyless: 401 with a credential reads #{keyed}"
    # Station places the credential after the auth step, which leaves no mark.
    if ProjectNameUtilities::OPTION["extend"]["retired"].nil? && !(config["feature"] || {}).key?("station")
      assert_equal bare, answer.call({ "feature" => { "station" => { "active" => true } }, "extend" => [Station.new] })
      puts "keyless: 401 with station active reads bare"
    end
    return unless credential.empty?

    # What the caller sets under the scheme's name goes out where the client
    # places no credential and gives way to the one it places, once either way,
    # and the refusal names no option. A set of several schemes has no one name.
    schemes = FIRST.nil? ? [] : FIRST["scheme"] || []
    scheme = schemes[0] || { "auth" => options["auth"] }
    if 1 < schemes.length || (needs.empty? && (scheme["auth"] || {})["name"].nil?)
      puts "keyless: 401 with the caller's own credential: none, the first set has no one name"
      return
    end
    sent = replaced = read = 0
    ways(scheme, "OWN01").product([{}, { "auth" => OFF }, keys]).each do |way, opts|
      _, wire, said = answer401(opts.merge(way), scheme)
      which = [way, opts, wire].inspect
      value = carried(wire, scheme)
      if opts.equal?(keys)
        refute_nil value, which
        refute_match(/OWN01|, /, value, which)
        replaced += 1
      else
        assert_equal "OWN01", value, which
        sent += 1
      end
      assert_equal bare, said, which
      read += 1
    end
    puts "keyless: 401 with the caller's own #{where_of(scheme)}: sent #{sent}, replaced #{replaced}, bare #{read}"
  end

  # A client that records each request it sends, by its URL and the probe
  # headers it carries, and a call that sends one directly and one by an
  # operation's steps, each as the first call sent it.
  def probe_client(sent)
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      sent << [fullurl.to_s,
        given.keys.map { |k| k.to_s.downcase }.select { |k| k.start_with?("x-probe-") }.sort]
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    # A base of the client's own: a write into the constant would move the
    # expected URL with it. A project may start cache for every client,
    # which would answer the repeats, or add a prefix to every path.
    client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE.dup, "auth" => OFF,
      "path" => { "prefix" => "", "suffix" => "" }, "headers" => { "x-probe-a" => "1" },
      "feature" => { "cache" => OFF }, "utility" => { "fetcher" => fetcher } }))
    point = { "parts" => [], "args" => { "params" => [] }, "params" => [], "alias" => {}, "transform" => {} }
    urls = nil
    call = lambda do
      start = sent.length
      assert_equal true, client.direct({ "path" => "/probe", "method" => "GET" })["ok"]
      utility = client.get_utility
      ctx = utility.make_context.call({ "opname" => "list", "point" => point }, client.get_root_ctx)
      [utility.make_spec, utility.make_request, utility.make_response].each do |step|
        _, err = step.call(ctx)
        raise err unless err.nil?
      end
      assert_nil ctx.result&.err, ctx.result&.err.to_s
      got = sent[start..]
      assert_equal [["x-probe-a"]] * 2, got.map(&:last), "a write reached the request"
      urls ||= got.map(&:first)
      assert_equal "https://keyless.example.test/probe", urls[0]
      assert_equal urls, got.map(&:first), "a write reached the request"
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

  # options copies the map the client reads: a write into the copy, at any
  # depth or into a string, or a replaced entry, changes no request, sent
  # directly or by an operation's steps, and no later copy holds it.
  def test_construction_a_write_into_the_options_changes_no_request
    sent = []
    client, call = probe_client(sent)
    written = "https://written.example.test"
    call.call
    copy = client.options
    RUNNER.walk(copy, RUNNER.path_of("headers"))["x-probe-b"] = "2"
    RUNNER.walk(copy, RUNNER.path_of("base")) << "/written"
    call.call
    RUNNER.place(copy, RUNNER.path_of("base"), written)
    call.call
    RUNNER.place(copy, RUNNER.path_of("headers"), { "x-probe-c" => "3" }, true)
    call.call
    assert_equal 8, sent.length
    read = client.options
    assert_equal KEYLESS_BASE, RUNNER.walk(read, RUNNER.path_of("base"))
    assert_equal ["x-probe-a"],
      (RUNNER.walk(read, RUNNER.path_of("headers")) || {}).keys.select { |k| k.to_s.start_with?("x-probe-") }
  end

  # What make_options refuses these with: its code and message.
  def refusal(options, config = CONFIG)
    made(options, config)
    ["", "nothing was refused: #{options.inspect}"]
  rescue ProjectNameError => err
    [err.code, err.message]
  end

  # Each refused alone, auth off beside it where that is another key.
  def check(cases)
    off = RUNNER.path_of("auth.active")
    failed = cases.filter_map do |options, code, at, text|
      given = Marshal.load(Marshal.dump(options))
      RUNNER.place(given, off, false) if off.split(".")[0] != at.split(".")[0]
      got, message = refusal(given)
      words = ": the #{at} option #{text}"
      next if code == got && message.end_with?(words)
      "#{options.inspect}: wanted #{code} ending #{words.inspect}, got #{got}: #{message}"
    end
    assert_empty failed, failed.join("\n")
  end

  # Each former path an active option lists, naming each option set there now.
  def moved_cases
    taken = Hash.new { |h, k| h[k] = [] }
    ENTRIES.select { |entry| entry["active"] == true }.each do |entry|
      (entry["was"] || []).each { |was| taken[was] << entry["path"] }
    end
    taken.sort.map do |was, paths|
      [placed(was, "sample"), "option_moved", was, "has moved: set #{paths.sort.join(" or ")} instead"]
    end
  end

  # A value as an option's record writes it: null, an integer, or a quoted string.
  def literal(text)
    return nil if text == "null"
    return text.to_i if text.match?(/\A-?\d+\z/)
    %w[' "].include?(text[0]) ? text[1...-1] : text
  end

  SAMPLES = { "string" => "prod", "map" => { "region" => "eu" }, "number" => 1, "null" => nil }.freeze

  # A value in the form an option had, at the path it had it.
  def earlier_cases
    ENTRIES.filter_map do |entry|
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
    ENTRIES.filter_map do |entry|
      next unless entry["retired"].is_a?(String)
      [placed(entry["path"], true), "option_retired", entry["path"], "is retired: #{entry["retired"]}"]
    end
  end

  # A credential no scheme reads, at its path or at a former path only such
  # options list, the first of them in the table giving the reason.
  def unused_cases
    listed = ENTRIES.select { |entry| entry["active"] == true }.flat_map { |entry| entry["was"] || [] }
    cases = {}
    ENTRIES.each do |entry|
      next unless entry["unused"].is_a?(String)
      [entry["path"], *(entry["was"] || [])].each do |at|
        next if listed.include?(at) || cases.key?(at)
        cases[at] = [placed(at, "sample"), "option_unused", at, "is not used: #{entry["unused"]}"]
      end
    end
    cases.values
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
    values = cases.map { |c| RUNNER.walk(c[0], c[2]) }
    assert(values.any? { |v| v.is_a?(String) } && values.include?(nil), values.inspect)
    check(cases)
    puts "retyped: refused #{cases.length} value(s)"
  end

  def test_construction_refuses_a_retired_option
    cases = retired_cases
    refute_empty cases, "this SDK's table retires no option"
    check(cases)
    puts "retired: refused #{cases.length} option(s)"
  end

  # A client outside test mode has to set a required option, and one of a
  # feature's only where it turns the feature on, however it does.
  def test_construction_a_required_option
    required = ENTRIES.select { |entry| true == entry["required"] }
    skip "this SDK requires no option" if required.empty?
    config = ProjectNameConfig.shared_config
    at = ->(name) { RUNNER.path_of("feature.#{name}.active") }
    given = lambda do |on, testmode = false|
      opts = RUNNER.as_given({ "base" => KEYLESS_BASE, "auth" => OFF })
      paths = on.map(&at) + (testmode ? [ProjectNameUtilities::OPTION["test.active"]["path"]] : [])
      paths.each { |path| RUNNER.place(opts, path, true) }
      opts
    end
    # The config as a model that turns the feature on leaves it.
    switched = lambda do |name|
      cfg = ProjectNameConfig.make_config
      inside = "#{RUNNER.path_of("feature")}.#{name}."
      path = at.call(name)
      RUNNER.place(cfg, path.start_with?(inside) ? "feature.#{name}.options.#{path[inside.length..]}" :
        "options.#{path}", true)
      cfg
    end

    # A test client is refused for none, and shows which start with no value.
    names = required.filter_map { |entry| entry["feature"] }.uniq - ["test"]
    held = made(given.call(names, true), config)
    unset = required.select { |entry| [nil, ""].include?(RUNNER.walk(held, entry["path"])) }
    own = names.select { |name| true == RUNNER.walk(made(given.call([], true), config), at.call(name)) }
    refused = created = 0
    judge = lambda do |options, on, cfg = config|
      want = unset.find { |entry| entry["feature"].nil? || on.include?(entry["feature"]) }
      code, message = refusal(options, cfg)
      if want.nil?
        assert_equal "", code, message
        created += 1
      else
        assert_equal "option_required", code, message
        assert message.end_with?(": the #{want["path"]} option is required"), message
        refused += 1
      end
    end

    judge.call(given.call([]), own)
    names.each do |name|
      others = own - [name]
      off = given.call([])
      RUNNER.place(off, at.call(name), false)
      judge.call(given.call([name]), others + [name])
      judge.call(given.call([]), others + [name], switched.call(name))
      judge.call(off, others)
      judge.call(off, others, switched.call(name))
      next unless at.call(name) == "#{RUNNER.path_of("feature")}.#{name}.active"
      listed = given.call([])
      RUNNER.place(listed, RUNNER.path_of("feature"), [{ "name" => name, "active" => true }], true)
      judge.call(listed, others + [name])
    end
    puts "required: refused #{refused} client(s), created #{created} with its feature off"
  end

  def test_construction_refuses_a_credential_no_scheme_reads
    cases = unused_cases
    # A path an active option lists is refused as moved, though an unused
    # option sits at it.
    moved = moved_cases.to_h { |c| [c[2], c] }
    taken = ENTRIES.select { |entry| entry["unused"].is_a?(String) && moved.key?(entry["path"]) }
      .map { |entry| moved[entry["path"]] }
    skip "this SDK reads every credential its table holds" if cases.empty? && taken.empty?
    check(cases + taken)
    puts "unused: refused #{cases.length} key(s), #{taken.length} an active option took over"
  end

  # Given several keys it refuses, the constructor names the deepest, and of
  # keys as deep, the first in the option table, whatever order they are given in.
  def test_construction_refuses_the_deepest_key_first
    first = {}
    ENTRIES.each do |entry|
      ats = (entry["active"] == true ? entry["was"] || [] : []) +
        (entry["retired"].is_a?(String) ? [entry["path"]] : [])
      ats.each { |at| first[at] ||= entry["slot"] }
    end
    cases = (moved_cases + retired_cases).each_with_index.sort_by { |c, i| [first[c[2]], i] }.map(&:first)
    depth = ->(c) { c[2].split(".").length }
    apart = ->(a, b) { a[2].split(".")[0] != b[2].split(".")[0] }
    pair = lambda do |deeper|
      cases.each do |a|
        b = cases.find do |c|
          first[c[2]] > first[a[2]] && apart.(a, c) && (deeper ? depth.(c) > depth.(a) : depth.(c) == depth.(a))
        end
        return [a, b] unless b.nil?
      end
      flunk "no two keys to compare: #{cases.map { |c| c[2] }.join(", ")}"
    end
    names = lambda do |want, options|
      code, message = refusal(options)
      assert_equal want[1], code, message
      assert message.end_with?(": the #{want[2]} option #{want[3]}"), message
    end

    # A shallow key early in the table and a deeper one after it: the first in
    # the table alone would name the shallow one.
    shallow, deep = pair.(true)
    early, late = pair.(false)
    [[deep, shallow], [early, late]].each do |want, other|
      names.(want, want[0].merge(other[0]))
      names.(want, other[0].merge(want[0]))
    end
    puts "deepest: #{deep[2]} over #{shallow[2]}, #{early[2]} over #{late[2]}"
  end

  def test_construction_test_active_puts_the_client_in_test_mode
    testmode = placed(ProjectNameUtilities::OPTION["test.active"]["path"], true)
    out = made(testmode)
    assert_equal true, RUNNER.walk(out, ProjectNameUtilities::OPTION["test.active"]["path"])
    assert_equal true, RUNNER.walk(out, RUNNER.path_of("feature.test.active")),
      RUNNER.walk(out, ProjectNameUtilities::OPTION["feature"]["path"]).inspect
    client = ProjectNameSDK.new(testmode)
    assert_equal true, RUNNER.walk(client.options, RUNNER.path_of("feature.test.active"))
  end

  # A caller's list replaces the default whole, never merged with it by index,
  # whether the option's own default or a config's list sits beneath it.
  def test_construction_a_list_replaces_its_default_whole
    lists = ENTRIES.select { |e| e["active"] == true && e["default"].is_a?(Array) && 1 < e["default"].length }
    refute_empty lists, "this SDK's table has no list of two or more defaults"
    listed = Marshal.load(Marshal.dump(CONFIG["options"]))
    lists.each { |entry| RUNNER.place(listed, entry["path"], entry["default"].reverse) }
    lists.each do |entry|
      [CONFIG, CONFIG.merge("options" => listed)].each do |cfg|
        beneath = RUNNER.walk(cfg["options"], entry["path"])
        beneath = entry["default"] if beneath.nil?
        given = placed(RUNNER.path_of("auth.active"), false)
        RUNNER.place(given, entry["path"], [entry["default"][0]])
        assert_equal [entry["default"][0]], RUNNER.walk(made(given, cfg), entry["path"]), entry["path"]
        assert_equal beneath, RUNNER.walk(made(placed(RUNNER.path_of("auth.active"), false), cfg),
          entry["path"]), entry["path"]
      end
    end
    puts "lists: #{lists.map { |e| e["path"] }.join(", ")} replaced whole"
  end

  # A feature that starts has the settings the model gives it, whether its
  # switch alone is given or the model starts it, and wherever this SDK sets
  # the switch.
  def test_construction_a_feature_that_starts_has_the_models_settings
    config = ProjectNameConfig.shared_config
    features = config["feature"] || {}
    held = 0
    [nil, *features.keys].each do |on|
      given = RUNNER.as_given({ "base" => KEYLESS_BASE, "auth" => OFF })
      RUNNER.place(given, RUNNER.path_of("feature.#{on}.active"), true) unless on.nil?
      options = RUNNER.filled(given)
      out = made(options, config)
      features.each do |name, own|
        next unless true == RUNNER.walk(out, RUNNER.path_of("feature.#{name}.active"))
        (own["options"] || {}).each do |key, value|
          path = "#{RUNNER.path_of("feature")}.#{name}.#{key}"
          next if "active" == key || !RUNNER.walk(options, path).nil?
          assert value == RUNNER.walk(out, path), "#{path}: #{RUNNER.walk(out, path).inspect}"
          held += 1
        end
      end
    end
    puts "features: a client held #{held} setting(s) of the model"
  end

  # Each map an option with a default sits in: an empty one is filled, and a
  # value of another kind is refused, never replaced by the defaults. So is one
  # in place of the feature map that test mode switches the mock on in.
  def test_construction_refuses_a_value_given_where_an_option_takes_a_map
    typed = ENTRIES.select { |e| e["active"] == true && e.key?("default") }
    maps = typed.flat_map do |e|
      keys = e["path"].split(".")
      (1...keys.length).map { |i| keys[0, i].join(".") }
    end.uniq.sort
    refute_empty maps, "this SDK's table has no option with a default inside a map"

    maps.each do |path|
      given = placed(path, {})
      RUNNER.place(given, RUNNER.path_of("auth.active"), false)
      out = made(given)
      typed.select { |e| e["path"].start_with?(path + ".") }.each do |e|
        assert_equal e["default"], RUNNER.walk(out, e["path"]), e["path"]
      end
    end

    testmode = lambda do |opts|
      RUNNER.place(opts, ProjectNameUtilities::OPTION["test.active"]["path"], true)
      opts
    end
    cases = maps.flat_map { |path| [123, "x"].map { |value| placed(path, value) } } +
      [ProjectNameUtilities::OPTION["feature"]["path"], RUNNER.path_of("feature.test")]
        .map { |path| testmode.call(placed(path, 5)) }
    cases.each do |opts|
      err = assert_raises(ProjectNameError) { made(opts) }
      assert_equal "options_invalid", err.code, "#{JSON.generate(opts)}: #{err.message}"
    end
    puts "construction: refused #{cases.length} value(s) given where a map is expected"
  end

  # What one request of a client of these options carried.
  def sent(options)
    JSON.generate(directly(options)[1])
  end

  # Each scheme a set sends alone, placing a credential, reads it from the
  # options its kind binds, wherever this SDK sets them; auth off sends none.
  def test_construction_a_credential_goes_through_its_scheme
    placing = SETS.select { |s| (s["scheme"] || []).length == 1 }.map { |s| s["scheme"][0] }
      .select { |s| %w[apikey bearer basic].include?(s["kind"]) }
    skip("this SDK declares no scheme placing a credential that a set sends alone") if placing.empty?
    pair = ["ZZKEY01:ZZPASS01"].pack("m0")
    placing.each do |scheme|
      keys = RUNNER.credential("ZZKEY01", "ZZPASS01", scheme)
      refute_empty keys, scheme.inspect
      wire = sent(scheme["name"].to_s.empty? ? keys : keys.merge("auth" => { "scheme" => scheme["name"] }))
      assert_includes wire, scheme["kind"] == "basic" ? pair : "ZZKEY01"
      off = sent(keys.merge("auth" => OFF))
      refute_includes off, "ZZKEY01"
      refute_includes off, "ZZPASS01"
      puts "credential: #{scheme["kind"]} through #{RUNNER.slot_ids(scheme).join(", ")}, none with auth off"
    end
  end

  # The options a client of this SDK's own config makes, where the generator
  # sets each. A base of its own leaves the set to the caller and the values.
  def chose(options)
    RUNNER.at_home(made(RUNNER.at_path({ "base" => KEYLESS_BASE }.merge(options)), ProjectNameConfig.shared_config))
  end

  def chosen(options)
    (chose(options)["auth"] || {})["scheme"]
  end

  def refused_by(options, code, *words)
    err = assert_raises(ProjectNameError) { chose(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def carries?(name)
    !((ProjectNameConfig.shared_config["feature"] || {})[name]).nil?
  end

  # A value for each option a set's schemes read, and the signer on where the
  # set signs and this SDK carries it.
  def keys_of(set)
    keys = holding(RUNNER.set_ids(set).map { |id| self.class.id_path(id) }, "v1")
    if set["scheme"].any? { |s| "hmac" == s["kind"] } && carries?("hmac")
      RUNNER.place(keys, RUNNER.path_of("feature.hmac.active"), true)
    end
    keys
  end

  # The options with the secrets and station features off, where this SDK carries
  # them: a model that switches one on exempts every client from the refusal.
  def quietly(options)
    %w[secrets station].each do |name|
      RUNNER.place(options, RUNNER.path_of("feature.#{name}.active"), false) if carries?(name)
    end
    options
  end

  # Whether a client of a set can be built outside test mode.
  def buildable?(set)
    set["scheme"].none? { |s| "hmac" == s["kind"] } || carries?("hmac") || (set["credential"] || []).empty?
  end

  # A request the server refuses as unauthorized, for a client of these options:
  # the client, what it sent, and the message. Its operation declares the
  # scheme's name as an argument, which the call's match gives or not, or that
  # of the entity whose binary handle makes the call.
  def answer401(options, scheme = nil, match = nil, held = nil)
    wire = nil
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      wire = { "url" => fullurl, "headers" => lowered(fetchdef) }
      [{ "status" => 401, "statusText" => "Unauthorized", "headers" => { "content-type" => "application/json" },
         "json" => -> { {} }, "body" => "{}" }, nil]
    end
    client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }.merge(options)))
    utility = client.get_utility
    args = { "params" => [] }
    unless scheme.nil?
      where, name = where_of(scheme), name_of(scheme)
      args[where] = [{ "name" => name, "orig" => name, "kind" => where }]
    end
    point = { "parts" => [], "args" => args, "params" => [], "alias" => {}, "transform" => {} }
    through = held.nil? ? {} : { "match" => held, "ctrl" => { "transfer" => { "slot" => "", "direction" => "write" } } }
    ctx = utility.make_context.call({ "opname" => "list", "point" => point, "reqmatch" => match }.merge(through),
      client.get_root_ctx)
    [utility.make_spec, utility.make_request, utility.make_response].each do |step|
      _, err = step.call(ctx)
      raise err unless err.nil?
    end
    err = ctx.result&.err
    assert_equal "request_status", err.respond_to?(:code) ? err.code : nil, err.to_s
    assert_equal 401, ctx.result.status
    [client, wire, err.to_s]
  end

  # A set is named by its schemes' declared names joined by +, in any order; a
  # set of one scheme by that name, or by a kind no other scheme has. A name no
  # set sends alone, an unknown name and a shared kind are refused, listing the sets.
  def test_construction_auth_scheme_names_a_set
    named = SETS.select { |s| "" != s["name"] && buildable?(s) }
    skip("this SDK declares no named set") if named.empty?
    schemes = SETS.flat_map { |s| s["scheme"] }.each_with_object({}) { |s, all| all[s["name"]] = s }.values
    kinds = schemes.map { |s| s["kind"] }
    bykind = 0
    named.each do |set|
      names = set["scheme"].map { |s| s["name"] }
      [set["name"], names.reverse.join("+")].each do |name|
        assert_equal set["name"], chosen(keys_of(set).merge("auth" => { "scheme" => name })), name
      end
      kind = set["scheme"][0]["kind"]
      next unless names.length == 1 && kinds.count(kind) == 1 && schemes.none? { |s| kind == s["name"] }
      assert_equal set["name"], chosen(keys_of(set).merge("auth" => { "scheme" => kind })), kind
      bykind += 1
    end
    refused_by({ "auth" => { "scheme" => "zznoset" } }, "scheme_unknown", "'zznoset'",
      SETS.map { |s| s["name"] }.join(", "))
    alone = SETS.select { |s| s["scheme"].length == 1 }.map { |s| s["scheme"][0]["name"] }
    inner = schemes.find { |s| !alone.include?(s["name"]) }
    unless inner.nil?
      refused_by({ "auth" => { "scheme" => inner["name"] } }, "scheme_unknown", "'#{inner["name"]}'",
        SETS.find { |s| s["scheme"].any? { |x| inner["name"] == x["name"] } }["name"])
    end
    shared = kinds.find { |k| kinds.count(k) > 1 && schemes.none? { |s| k == s["name"] } }
    refused_by({ "auth" => { "scheme" => shared } }, "scheme_ambiguous", "'#{shared}'") unless shared.nil?
    puts "sets: named #{named.length} set(s), #{bykind} by kind, refused " \
      "#{1 + (inner.nil? ? 0 : 1) + (shared.nil? ? 0 : 1)} name(s)"
  end

  # With none named, the server in use names the set; else the first set whose
  # every option has a value; else the first, sent with what it has.
  def test_construction_with_no_set_named_the_first_whose_every_option_has_a_value
    usable = SETS.select { |s| buildable?(s) }
    skip("this SDK declares one set") if SETS.length < 2 || usable.length < 2
    met = 0
    usable.each do |set|
      given = RUNNER.set_ids(set)
      expected = SETS.find { |s| RUNNER.set_ids(s).all? { |id| given.include?(id) } }
      assert_equal expected["name"], chosen(keys_of(set)), set["name"]
      met += 1 if expected.equal?(set)
    end
    assert_equal FIRST["name"], chosen({ "test" => { "active" => true } })
    byserver = 0
    (ProjectNameConfig.shared_config["servers"] || []).reject { |s| s["set"].nil? }.each do |server|
      set = SETS.find { |s| server["set"] == s["name"] }
      next if set.nil? || !buildable?(set)
      assert_equal set["name"], chosen(keys_of(set).merge("server" => { "name" => server["name"] }))
      byserver += 1
    end
    puts "sets: chose #{met} of #{usable.length} set(s) by their values, #{byserver} by the server"
  end

  # Where the project requires its credential, a client no set of which it can
  # send is refused, naming every set that needs one, sets by or and options by
  # and; a set the caller names is refused without its own options, by path.
  def test_construction_refuses_a_client_that_can_send_no_set_naming_each
    required = SETS.reject { |s| (s["credential"] || []).empty? }
    skip("this SDK's project requires no credential of its first set") if required.empty? || (FIRST["credential"] || []).empty?
    words = if required.length > 1
      "set " + required.map { |s| s["credential"].map { |id| "`#{self.class.id_path(id)}`" }.join(" and ") }.join(", or ")
    else
      "set the #{FIRST["credential"].map { |id| self.class.id_path(id) }.join(" and ")} option"
    end
    refused_by(quietly({}), "auth_required", words, "set #{RUNNER.path_of("auth.active")} to false")
    named = 0
    required.select { |s| "" != s["name"] && buildable?(s) }.each do |set|
      refused_by(quietly({}).merge("auth" => { "scheme" => set["name"] }), "auth_required",
        "set the #{set["credential"].map { |id| self.class.id_path(id) }.join(" and ")} option")
      chose(quietly(keys_of(set)).merge("auth" => { "scheme" => set["name"] }))
      named += 1
    end
    puts "sets: refused naming #{required.length} set(s), and #{named} named set(s) without their own options"
  end

  # auth.name and auth.prefix place the credential of a set of one scheme; a
  # set of several places each where the API declares it, and refuses either.
  def test_construction_a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix
    several = SETS.select { |s| s["scheme"].length > 1 && buildable?(s) }
    skip("every set of this SDK holds one scheme") if several.empty?
    several.each do |set|
      %w[name prefix].each do |key|
        refused_by(keys_of(set).merge("auth" => { "scheme" => set["name"], key => "zz" }), "set_placement",
          "'#{set["name"]}'", RUNNER.path_of("auth.#{key}"))
      end
    end
    puts "sets: refused auth.name and auth.prefix for #{several.length} set(s) of several schemes"
  end

  # What one request carries under a scheme, where that scheme places it.
  def carried(wire, scheme)
    where, name = where_of(scheme), name_of(scheme)
    headers = wire["headers"] || {}
    found = []
    if "query" == where
      found = URI.decode_www_form(URI.parse(wire["url"].to_s).query || "").select { |key, _| name == key }.map(&:last)
    elsif "cookie" == where
      headers["cookie"].to_s.split(";").each do |piece|
        key, val = piece.strip.split("=", 2)
        found << val.to_s if name == key
      end
    elsif headers.key?(name.downcase)
      found << headers[name.downcase]
    end
    found.empty? ? nil : found.join(", ")
  end

  def formed(scheme, value)
    auth = scheme["auth"] || {}
    prefix = "header" == (auth["in"] || "header") && auth["prefix"].is_a?(String) ? auth["prefix"] : ""
    prefix.empty? ? value : "#{prefix} #{value}"
  end

  # Whether both schemes send under one name in one place.
  def alike(one, two)
    at = lambda do |scheme|
      where, name = where_of(scheme), name_of(scheme)
      [where, "header" == where ? name.downcase : name]
    end
    at.call(one) == at.call(two)
  end

  # The schemes of a set whose credential goes out: of those alike, the last.
  def sending(set)
    set["scheme"].reject.with_index { |x, i| set["scheme"].drop(i + 1).any? { |y| alike(x, y) } }
  end

  # The schemes of a set that no other scheme of it is alike to.
  def unshared(set)
    set["scheme"].reject { |x| set["scheme"].any? { |y| !x.equal?(y) && alike(x, y) } }
  end

  # With no feature placing it, each scheme of a set of several sends its own
  # options where the API declares it, whether the set is named or chosen by
  # its values. Of schemes that share a place the last one's credential is there.
  def test_construction_a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it
    several = SETS.select do |s|
      s["scheme"].length > 1 && s["scheme"].all? { |x| %w[apikey bearer basic].include?(x["kind"]) }
    end
    skip("this SDK declares no set of several schemes that each place a credential") if several.empty?
    count = 0
    several.each do |set|
      own = set["scheme"].each_index.map { |i| ["ZZSET#{i}A", "ZZSET#{i}B"] }
      keys = set["scheme"].each_with_index.map do |scheme, i|
        RUNNER.credential(own[i][0], "basic" == scheme["kind"] ? own[i][1] : nil, scheme)
      end.reduce({}, :merge)
      ways = [keys.merge("auth" => { "scheme" => set["name"] })]
      ways << keys if set["name"] == chosen(keys)
      ways.each do |options|
        wire = JSON.parse(sent(quietly(options)))
        sending(set).each do |scheme|
          key, pass = own[set["scheme"].index { |x| x.equal?(scheme) }]
          value = "basic" == scheme["kind"] ? ["#{key}:#{pass}"].pack("m0") : key
          assert_equal formed(scheme, value), carried(wire, scheme),
            "#{set["name"]}: #{scheme["name"]}: #{JSON.generate(wire)}"
          count += 1
        end
      end
    end
    puts "sets: placed #{count} credential(s) of #{several.length} set(s) of several schemes, " \
      "each where its scheme declares it"
  end

  # A client of these options, and what its one direct call sent.
  def directly(options, args = {})
    seen = []
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      seen << { "url" => fullurl, "headers" => lowered(fetchdef) }
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    client = ProjectNameSDK.new(RUNNER.at_path(options.merge("base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher })))
    res = client.direct({ "path" => "/probe", "method" => "GET" }.merge(args))
    assert_equal true, res["ok"], "the request failed: #{res["err"].inspect}"
    assert_equal 1, seen.length, "one request"
    [client, seen[0]]
  end

  # The schemes of a set that place a credential, where a signer signs.
  def placers(set)
    ((set || {})["scheme"] || []).reject { |scheme| "hmac" == scheme["kind"] }
  end

  # Whether a value that went out as a credential is one the cleaned copies mask.
  def registered(client, value)
    !client.get_utility.clean.call(client.get_root_ctx, { "probe" => value }).inspect.include?(value)
  end

  # A key for the first set, which may need no option.
  def first_keys(value)
    FIRST_NEEDS.empty? ? RUNNER.credential(value) : holding(FIRST_NEEDS, value)
  end

  # auth.name moves the credential of a set of one scheme. What the caller sets
  # under either name goes out where the client places none, and is a value to
  # clean; both names give way to a credential the client places.
  def test_construction_what_a_caller_sets_under_a_renamed_credential
    declared = placers(FIRST)
    if 1 != declared.length || 1 != FIRST["scheme"].length || KEYED
      skip("the first set of this SDK places no one credential a client could rename")
    end
    skip_resolved
    renamed = "X-App-Id"
    without = [{ "auth" => { "name" => renamed, "active" => false } }]
    without << { "auth" => { "name" => renamed } } if FIRST_REQUIRED.empty?
    where = where_of(declared[0])
    moved = scheme_at(where, renamed)
    sent = replaced = 0
    [declared[0], moved].flat_map { |scheme| ways(scheme, "RENAMED01").map { |way| [scheme, way] } }.each do |scheme, way|
      without.each do |options|
        client, wire, = answer401(options.merge(way), scheme)
        assert_equal "RENAMED01", carried(wire, scheme), [way, options, wire].inspect
        assert registered(client, "RENAMED01"), "#{way} went out unregistered"
        sent += 1
      end
      _, wire, = answer401(first_keys("KEYED01").merge("auth" => { "name" => renamed }).merge(way), scheme)
      refute_includes wire.inspect, "RENAMED01", "#{way} went out beside the credential"
      refute_nil carried(wire, moved), wire.inspect
      refute_includes carried(wire, moved), ", ", wire.inspect
      replaced += 1
    end
    puts "renamed: the caller's #{where} went out #{sent} time(s) and gave way #{replaced} time(s)"
  end

  # A client's header replaces the default of the same name, so one goes out.
  def test_construction_a_clients_header_replaces_a_default_whatever_its_case
    names = (CONFIGURED["headers"] || {}).keys
    skip("this SDK sends no header by default") if names.empty?
    names.flat_map { |name| spellings(name) }.each do |own|
      _, wire = directly({ "auth" => OFF, "headers" => { own => "CLIENT01" } })
      assert_equal "CLIENT01", wire["headers"][own.downcase], wire.inspect
    end
  end

  # What a call passes under a name, itself or as its operation's argument, goes
  # out in place of the client's and of the credential, and the call is not
  # changed. A query argument gives way to the credential, and is then no secret.
  def test_construction_what_a_call_passes_replaces_the_clients_whatever_a_headers_case
    cases = [[scheme_at("header", "x-probe-a"), { "auth" => OFF }]]
    first = placers(FIRST)[0]
    cases << [first, { "auth" => OFF }] unless first.nil?
    cases << [first, first_keys("KEYED01")] unless first.nil? || 1 != FIRST["scheme"].length
    sent = 0
    cases.each_with_index do |(scheme, options), i|
      name = name_of(scheme)
      clients = ways(scheme, "CLIENT01")
      calls = "query" != where_of(scheme) ? ways(scheme, "CALL01").reverse :
        [{ "query" => { name => "CALL01" } }, { "path" => "/probe?#{name}=CALL01" }]
      calls.zip(clients.cycle).each do |call, own|
        passed = Marshal.load(Marshal.dump(call))
        client, wire = directly(options.merge(own), call)
        assert_equal "CALL01", carried(wire, scheme), [passed, own, wire].inspect
        assert_equal passed, call, "the call was changed"
        assert 0 == i || registered(client, "CALL01"), "#{passed} went out unregistered"
        client, wire, = answer401(options.merge(own), scheme, { name => "CALL01" })
        yields = "query" == where_of(scheme) && 2 == i
        assert_equal yields ? "KEYED01" : "CALL01", carried(wire, scheme), ["an argument", own, wire].inspect
        refute yields && registered(client, "CALL01"), "what gave way was registered"
        # Through a binary handle, what the entity's match holds is the call's own.
        _, wire, = answer401(options.merge(own), scheme, nil, { name => "HELD01" })
        assert_equal yields ? "KEYED01" : "HELD01", carried(wire, scheme), ["a handle", own, wire].inspect
        sent += yields ? 1 : 2
      end
    end
    puts "call: what a call passed went out #{sent} time(s)"
  end

  # In a set of several, what the caller sets stands in for the one scheme it names
  # and goes out beside the credentials of the others. Under the first set's
  # name it gives way to another set, and goes out where that one sends nothing.
  def test_construction_what_a_caller_sets_beside_a_set
    raw = SETS.select do |s|
      (s["credential"] || []).empty? && s["scheme"].all? { |x| %w[apikey bearer basic].include?(x["kind"]) }
    end
    several = raw.select { |s| 1 < s["scheme"].length && unshared(s).any? }
    first = placers(FIRST)
    others = first.empty? ? [] : raw.reject do |s|
      s.equal?(FIRST) || s["scheme"].any? { |x| first.any? { |one| alike(one, x) } }
    end
    skip("no set of this SDK leaves a name for the caller to set") if several.empty? && others.empty?
    skip_resolved
    send = lambda do |set, way, keys, scheme|
      _, wire, said = answer401(keys.merge("auth" => { "scheme" => set["name"] }).merge(way), scheme)
      [wire, said, "#{set["name"]}: #{[way, wire].inspect}"]
    end
    beside = dropped = kept = 0
    several.each do |set|
      unshared(set).each do |scheme|
        rest = set["scheme"].reject { |x| x.equal?(scheme) }
        keys = rest.map { |x| RUNNER.credential("SETKEY01", nil, x) }.reduce({}, :merge)
        ways(scheme, "CALLER01").each do |way|
          wire, said, which = send.call(set, way, keys, scheme)
          assert_equal "CALLER01", carried(wire, scheme), which
          rest.each do |other|
            refute_nil carried(wire, other), which
            refute_includes carried(wire, other), ", ", which
          end
          assert_equal "request: 401: Unauthorized", said, which
          beside += 1
        end
      end
    end
    tried = first.flat_map { |scheme| ways(scheme, "CALLER01").map { |way| [scheme, way] } }
    others.product(tried).each do |set, (scheme, way)|
      wire, _, which = send.call(set, way, keys_of(set), scheme)
      assert_nil carried(wire, scheme), which
      dropped += 1
      wire, _, which = send.call(set, way, {}, scheme)
      assert_equal "CALLER01", carried(wire, scheme), which
      kept += 1
    end
    puts "sets: the caller's credential went out beside #{beside} credential(s), gave way to #{dropped} other set(s), " \
      "and went out for #{kept} that sent none"
  end

  # A set whose scheme needs a feature that is off, the signer or the secrets
  # feature that refreshes a token the caller does not hold, constructs where the
  # project does not require its credential, and an unauthorized answer names it.
  # What the caller sets under the scheme's name goes out in its place.
  def test_construction_a_401_names_the_feature_a_set_needs_that_is_off
    needing = SETS.select { |s| s["scheme"].any? { |x| !x["feature"].nil? } && "" != s["name"] }
    skip("no set of this SDK needs a feature") if needing.empty?
    named = refused = stood = 0
    needing.each do |set|
      signs = set["scheme"].any? { |x| "hmac" == x["kind"] }
      options = signs ? holding(RUNNER.set_ids(set).map { |id| self.class.id_path(id) }, "v1") : {}
      set["scheme"].select { |x| carries?(x["feature"]) }.each do |scheme|
        RUNNER.place(options, RUNNER.path_of("feature.#{scheme["feature"]}.active"), false)
      end
      options["auth"] = { "scheme" => set["name"] }
      unless (set["credential"] || []).empty?
        refused_by(options, signs ? "hmac_inactive" : "auth_required")
        refused += 1
        next
      end
      _, _, said = answer401(options)
      set["scheme"].reject { |x| x["feature"].nil? }.each do |scheme|
        assert_includes said, "the #{scheme["feature"]} feature is not active"
      end
      named += 1
      one = set["scheme"][0]
      header = (one["hmac"] || {})["header"].to_s
      next if 1 < set["scheme"].length || (signs && header.empty?)
      scheme = signs ? scheme_at("header", header) : one
      ways(scheme, "CALLER01").each do |way|
        _, wire, said = answer401(options.merge(way), scheme)
        assert_equal "request: 401: Unauthorized", said, way.inspect
        assert_equal "CALLER01", carried(wire, scheme), [way, wire].inspect
        stood += 1
      end
    end
    puts "features: #{named} set(s) constructed with a feature off and a 401 named it, #{refused} refused, " \
      "the caller's credential sent for one on #{stood} request(s)"
  end
end
