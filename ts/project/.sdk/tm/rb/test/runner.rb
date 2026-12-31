# ProjectName SDK test runner

require 'json'
require_relative '../ProjectName_sdk'

module ProjectNameTestRunner
  @env = {}

  # The content a file flow moves, by the rule apidef's content fixture pins.
  def self.file_content(content, size, seed)
    n = content == "text" ? 96 : 256
    ks = (0...size).map { |i| (seed + 7 * (i / 2)) % n }
    return ks.map { |k| k == 95 ? "\n" : (32 + k).chr }.join if content == "text"
    ks.pack("C*")
  end

  def self.load_env_local
    env_file = File.join(File.dirname(__FILE__), '..', 'SDKREL', '.env.local')
    return unless File.exist?(env_file)

    File.readlines(env_file, encoding: 'UTF-8').each do |line|
      line = line.strip
      next if line.empty? || line.start_with?('#')
      key, val = line.split('=', 2)
      next unless key && val
      @env[key.strip] = val.strip
    end
  end

  def self.getenv(key)
    @env[key] || ENV[key]
  end

  def self.env_override(m)
    live = getenv("PROJECTENV_TEST_LIVE")
    override = getenv("PROJECTENV_TEST_OVERRIDE")

    if live == "TRUE" || override == "TRUE"
      m.each_key do |key|
        envval = getenv(key)
        if envval && !envval.empty?
          envval = envval.strip
          if envval.start_with?('{')
            begin
              parsed = JSON.parse(envval)
              m[key] = parsed
              next
            rescue JSON::ParserError
            end
          end
          m[key] = envval
        end
      end
    end

    explain = getenv("PROJECTENV_TEST_EXPLAIN")
    m["PROJECTENV_TEST_EXPLAIN"] = explain if explain && !explain.empty?

    m
  end

  def self.entity_list_to_data(list)
    out = []
    list.each do |item|
      if item.is_a?(Hash)
        out << item
      elsif item.respond_to?(:data_get)
        d = item.data_get
        out << d if d.is_a?(Hash)
      end
    end
    out
  end

  @test_control = nil

  # Load sdk-test-control.json from this test dir; cache. Returns the
  # empty-skip default if the file is missing or invalid.
  def self.load_test_control
    return @test_control unless @test_control.nil?
    ctrl_path = File.join(File.dirname(__FILE__), 'sdk-test-control.json')
    @test_control = begin
      JSON.parse(File.read(ctrl_path, encoding: 'UTF-8'))
    rescue StandardError
      {
        'version' => 1,
        'test' => { 'skip' => {
          'live' => { 'direct' => [], 'entityOp' => [] },
          'unit' => { 'direct' => [], 'entityOp' => [] },
        }},
      }
    end
    @test_control
  end

  # Check sdk-test-control.json for a skip entry. Returns [skip, reason].
  def self.is_control_skipped(kind, name, mode)
    ctrl = load_test_control
    skip = (ctrl.dig('test', 'skip', mode) || {})
    items = skip[kind] || []
    items.each do |item|
      if kind == 'direct' && item['test'] == name
        return [true, item['reason']]
      end
      if kind == 'entityOp'
        key = "#{item['entity']}.#{item['op']}"
        return [true, item['reason']] if key == name
      end
    end
    [false, nil]
  end

  # Extra SDK options every LIVE client is constructed with, read from
  # sdk-test-control.json `test.client.options`.
  #
  # The generated live client knows two things: the base URL (from the spec)
  # and the credential (from the environment). Everything else about how a
  # particular API wants to be talked to - which features to switch on, and
  # with what settings - is a property of THAT API, known to the project and
  # to nothing in the toolchain.
  #
  # Merged UNDER the generated fields, so the suite's own base/apikey/server
  # values win: this ADDS to the live client, it does not redirect it.
  #
  # Reserved fields are stripped HERE rather than at each merge site: the
  # generated hash only names a field when the model calls for one, so a
  # "base" in this block would face no competing value and would silently
  # redirect the whole suite - credential included - to another host.
  LIVE_RESERVED = %w[base path server apikey token username password key prefix suffix secret].freeze

  def self.live_client_options
    ctrl = load_test_control
    opts = ctrl.dig('test', 'client', 'options')
    return {} unless opts.is_a?(Hash)
    opts.reject { |k, _v| LIVE_RESERVED.include?(k) }
  end

  # Per-test live pacing delay (ms); default 500.
  def self.live_delay_ms
    ctrl = load_test_control
    v = ctrl.dig('test', 'live', 'delayMs')
    return v if v.is_a?(Integer) && v >= 0
    500
  end

  # A live check that did not pass, as main.kit.test.live.strict decides:
  # strict fails the test, lenient skips it with the same reason.
  def self.live_miss(strict, reason)
    raise Minitest::Assertion, reason if strict
    raise Minitest::Skip, reason
  end

  # An account holding no record for the test to read skips either way.
  def self.live_empty(reason)
    raise Minitest::Skip, reason
  end

  # A live list response's records: the body, or the first list an
  # envelope holds.
  def self.live_list(data)
    return data if data.is_a?(Array)
    return data.values.find { |v| v.is_a?(Array) } if data.is_a?(Hash)
    nil
  end

  # A live response for a message: the SDK's error, or else its status and
  # content type, never its body.
  def self.live_describe(result)
    return "no response" unless result.is_a?(Hash)
    err = result["err"]
    return (err.respond_to?(:message) ? err.message : err.to_s) unless err.nil?
    headers = result["headers"].is_a?(Hash) ? result["headers"] : {}
    ctype = headers.find { |k, _v| k.to_s.downcase == "content-type" }&.last
    "HTTP #{result["status"]}" + (ctype ? " #{ctype.to_s.split(";").first.strip}" : "")
  end

  # The record a create-less flow reads live: the first its list returns,
  # put where the flow reads the fixture's existing records.
  def self.live_existing(setup, strict, name, field, fallback)
    found = begin
      yield
    rescue StandardError => e
      live_miss(strict, "Live list discovery failed: #{e.message}")
    end
    live_miss(strict, "Live list discovery returned no list") unless found.is_a?(Array)
    live_empty("The account has no #{name} record to load") if found.empty?
    first = found[0]
    record = first.respond_to?(:data_get) ? first.data_get : first
    if !record.is_a?(Hash) || record[field].nil?
      if fallback.nil?
        live_miss(strict, "Live entity test blocked: the listed #{name} record has no #{field}, " \
          "and neither *_ENTID nor the load route's example gives one")
      end
      record = (record.is_a?(Hash) ? record : {}).merge(field => fallback)
    end
    (setup[:data]["existing"] ||= {})[name] = { "live01" => record }
  end

  # Identities compared by their string forms: a route parameter's
  # value is a string where the record may hold a number.
  def self.live_same_id(a, b)
    return a.nil? && b.nil? if a.nil? || b.nil?
    live_id_str(a) == live_id_str(b)
  end

  def self.live_id_str(v)
    v.is_a?(Float) && v.finite? && v == v.floor ? v.to_i.to_s : v.to_s
  end

  # Sleeps test.live.delayMs before a live request.
  def self.live_pace
    sleep(live_delay_ms / 1000.0)
  end

  # In a lenient live run a failing check skips, observing the live API.
  def self.live_observe(error, setup, strict)
    raise error if strict || !setup.is_a?(Hash) || !setup[:live] || error.is_a?(Minitest::Skip)
    raise Minitest::Skip, "live run, main.kit.test.live.strict is false: #{error.message}"
  end

  # Each option the model sets elsewhere than the generator: from where, to where.
  MOVED = ProjectNameUtilities::OPTION.values.reject { |entry| entry["home"].nil? }.freeze
  DEEPEST = ->(moves) {
    moves.each_with_index.sort_by { |move, i| [-move[0].split(".").length, i] }.map(&:first).freeze
  }
  TO_PATH = DEEPEST.call(MOVED.map { |entry| [entry["home"], entry["path"]] })
  TO_HOME = DEEPEST.call(MOVED.map { |entry| [entry["path"], entry["home"]] })

  # The options the model requires, each with the value a test that leaves it out gives.
  ASKED = ProjectNameUtilities::OPTION.select { |_, entry| entry.key?("example") }.freeze

  RETIRED = ProjectNameUtilities::OPTION.each_value.reject { |entry| entry["retired"].nil? }
    .map { |entry| entry["path"] }.freeze

  # Options a test writes at the generator's paths, at this SDK's model paths,
  # with each one this SDK requires that the test leaves out.
  def self.at_path(opts)
    filled(cleared(as_given(opts)))
  end

  # The same with nothing added: for a test whose subject is an option left out.
  def self.as_given(opts)
    moved(opts, TO_PATH)
  end

  # Options less each retired one they only clear, which this SDK refuses in any form.
  def self.cleared(opts)
    return opts if RETIRED.empty?
    changed(opts) do |out|
      RETIRED.each { |path| take(out, path.split(".")) if [false, ""].include?(walk(out, path)) }
    end
  end

  # Options this SDK hands back, where the generator sets them.
  def self.at_home(opts)
    moved(opts, TO_HOME)
  end

  # The option ids a scheme binds, a key or user slot before a secret.
  SLOTS = %w[key token user id pass secret].freeze

  # A scheme's options by slot, the credential's slot first.
  def self.slot_ids(scheme)
    slots = scheme.is_a?(Hash) ? scheme["slot"] : nil
    return [] unless slots.is_a?(Hash)
    slots.sort_by { |slot, _| SLOTS.index(slot) || -1 }.map { |_, id| id }
  end

  # A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
  def self.set_ids(found)
    ids = []
    schemes = found.is_a?(Hash) ? found["scheme"] : nil
    (schemes.is_a?(Array) ? schemes : []).each do |scheme|
      each = %w[client refresh].include?(scheme["kind"]) ? [(scheme["slot"] || {})["token"]] : slot_ids(scheme)
      each.each { |id| ids << id if id.is_a?(String) && !ids.include?(id) }
    end
    ids
  end

  # The option ids the first set binds, a key or user slot before a secret.
  def self.bound
    sets = ProjectNameConfig.shared_config["sets"] || []
    sets.empty? ? slot_ids((ProjectNameConfig.shared_config["schemes"] || [])[0]) : set_ids(sets[0])
  end

  # Each option by its id, and each active one by each path it was set at: a
  # former path several options list names the one the first set binds,
  # else the first. Built on first use, as the config is.
  class Names
    attr_reader :entries, :byname, :names, :quoted, :bykey

    def initialize
      bound = ProjectNameTestRunner.bound
      @entries = ProjectNameUtilities::OPTION.map { |id, entry| entry.merge("id" => id) }
      @byname = @entries.to_h { |entry| [entry["id"], entry] }
      claimed = @entries.sort_by { |entry| [bound.include?(entry["id"]) ? 0 : 1, entry["slot"].to_i] }
      claimed.each do |entry|
        next unless entry["active"] == true
        (entry["was"] || []).each do |was|
          @byname[was] = entry unless (@byname[was] || {})["active"] == true
        end
      end
      @names = @byname.keys
      # The earlier names a message can quote: camel-cased or dotted, never a word.
      @quoted = @names.select { |name| name != @byname[name]["id"] && name.match?(/[A-Z.]/) }
        .sort_by { |name| [-name.length, name] }
      # A feature's option by the key its source reads, where no id or former path names it.
      @bykey = {}
      @entries.each do |entry|
        next unless entry["active"] == true && !entry["feature"].nil?
        key = "feature.#{entry["feature"]}.#{entry["key"]}"
        @bykey[key] = entry["id"] unless @byname.key?(key)
      end
    end
  end

  def self.names
    @names ||= Names.new
  end

  # Where this SDK sets an option a test names by its id or by a path it was
  # set at. A name no option has, beneath one that has, follows it.
  def self.path_of(name)
    head = names.names.select { |n| name == n || name.start_with?(n + ".") }.max_by(&:length)
    head.nil? ? renamed(name, TO_PATH) : names.byname[head]["path"] + name[head.length..]
  end

  def self.home_of(path)
    renamed(path, TO_HOME)
  end

  def self.renamed(path, moves)
    move = moves.select { |from, _| path == from || path.start_with?(from + ".") }
      .max_by { |from, _| from.length }
    move.nil? ? path : move[1] + path[move[0].length..]
  end

  # Deepest first, each value leaves the maps it emptied and merges into a map
  # already at its new path.
  def self.moved(opts, moves)
    return opts if moves.empty?
    changed(opts) do |out|
      moves.each do |from, to|
        found, val = take(out, from.split("."))
        put(out, to.split("."), val) if found
      end
    end
  end

  # Options at their paths, with the example of each required one a live client
  # lacks but those at `left`: a feature's only where they, or the model, turn
  # the feature on, and for the scheme the set their own credential chooses.
  def self.filled(opts, *left)
    return opts if ASKED.empty?
    changed(opts || {}) do |out|
      next if %w[test.active feature.test.active].any? { |id| walk(out, path_of(id)) == true }
      ASKED.each do |id, entry|
        next if left.include?(entry["path"]) || !vacant?(out, entry["path"])
        next unless entry["feature"].nil? || turned_on?(out, entry["feature"])
        name = id == "auth.scheme" ? (set_of(out) || {})["name"].to_s : ""
        put(out, entry["path"].split("."), copy(name.empty? ? entry["example"] : name))
      end
    end
  end

  # Whether a value put at a path would replace none.
  def self.vacant?(node, path)
    path.split(".").each do |key|
      return false unless node.is_a?(Hash)
      return true unless node.key?(key)
      node = node[key]
    end
    false
  end

  def self.turned_on?(opts, name)
    path = path_of("feature.#{name}.active")
    given = walk(opts, path)
    true == (given.nil? ? walk(started, path) : given)
  end

  # The options of a client that sets none, read once.
  def self.started
    @started ||= ProjectNameSDK.test.options
  end

  # A copy of options, changed while a feature list is the map it names.
  def self.changed(opts)
    return opts unless opts.is_a?(Hash)
    out = copy(opts)
    list = out["feature"].is_a?(Array) ? out["feature"] : nil
    named = ->(item) { item.is_a?(Hash) && item["name"].is_a?(String) }
    unless list.nil?
      out["feature"] = list.select(&named).to_h { |item| [item["name"], copy(item.reject { |k, _| k == "name" })] }
    end
    yield out
    unless list.nil?
      fmap = out["feature"].is_a?(Hash) ? out["feature"] : {}
      out["feature"] = list.map { |item| named.call(item) ? { "name" => item["name"] }.merge(fmap[item["name"]] || {}) : item } +
        fmap.reject { |name, _| list.any? { |item| named.call(item) && name == item["name"] } }
          .map { |name, val| { "name" => name }.merge(val) }
    end
    out
  end

  def self.copy(val)
    val.is_a?(Hash) ? val.to_h { |k, v| [k, copy(v)] } : val
  end

  # Whether the value was there, even as nil, and the value.
  def self.take(node, keys)
    chain = [node]
    keys[0...-1].each do |key|
      node = node[key]
      return [false, nil] unless node.is_a?(Hash)
      chain << node
    end
    return [false, nil] unless node.key?(keys[-1])
    val = node.delete(keys[-1])
    i = chain.length - 1
    while i.positive? && chain[i].empty?
      chain[i - 1].delete(keys[i - 1])
      i -= 1
    end
    [true, val]
  end

  def self.put(node, keys, val)
    keys[0...-1].each do |key|
      node[key] = {} unless node[key].is_a?(Hash)
      node = node[key]
    end
    last = keys[-1]
    node[last] = node[last].is_a?(Hash) && val.is_a?(Hash) ? val.merge(node[last]) : val
  end

  # A value at a dotted path, merged with a map already there unless it replaces it.
  def self.place(node, path, value, replace = false)
    keys = path.split(".")
    keys[0...-1].each do |key|
      node[key] = {} unless node[key].is_a?(Hash)
      node = node[key]
    end
    here = node[keys[-1]]
    node[keys[-1]] = !replace && here.is_a?(Hash) && value.is_a?(Hash) ? here.merge(value) : value
  end

  def self.walk(node, path)
    path.split(".").each do |key|
      return nil unless node.is_a?(Hash)
      node = node[key]
    end
    node
  end

  # The options giving a scheme (the first set's by default) `value` and `second` by slot.
  def self.credential(value, second = nil, scheme = nil)
    ids = scheme.nil? ? bound : slot_ids(scheme)
    opts = {}
    ids.first(2).each_with_index do |id, i|
      val = i.zero? ? value : second
      place(opts, setting_path(id), val) unless val.nil?
    end
    opts
  end

  def self.setting_path(id)
    entry = ProjectNameUtilities::OPTION[id] || {}
    entry["home"] || entry["path"] || id
  end

  def self.kind(val)
    case val
    when nil then "null"
    when Array then "list"
    when Hash then "map"
    when true, false then "boolean"
    when Numeric then "number"
    when String then "string"
    else "other"
    end
  end

  def self.number(val)
    num = Float(val.to_s, exception: false)
    return val if num.nil?
    num == num.floor && num.finite? ? num.to_i : num
  end

  # A corpus value in a former form, given to `into` in today's; true where
  # it was one. A map holding keys no option has replaced a scalar: a number
  # sets each leaf; a string sets a list of its comma-separated parts, or a
  # number; nil switches it off.
  def self.former(name, value, into)
    table = names
    vkind = kind(value)
    mapped = vkind != "map" || value.keys.any? do |key|
      table.names.none? { |n| n == "#{name}.#{key}" || n.start_with?("#{name}.#{key}.") }
    end
    entry = table.entries.find do |e|
      e["earlier"].is_a?(Hash) && [name, path_of(name)].include?(e["earlier"]["at"]) &&
        vkind == e["earlier"]["from"] && mapped
    end
    return false if entry.nil?
    if entry["earlier"]["code"] == "option_moved"
      into.call(entry["id"], value)
    elsif vkind == "null"
      into.call("#{name}.active", false)
    elsif entry["id"] != name
      table.entries.each do |e|
        into.call(e["id"], value) if e["active"] == true && e["id"].start_with?("#{name}.")
      end
    else
      into.call(entry["id"], entry["default"].is_a?(Array) ?
        value.to_s.split(",").map(&:strip).reject(&:empty?) : number(value))
    end
    true
  end

  # The options a corpus case writes, where this SDK sets them: by id or
  # former path, in today's form, less any it does not take, a retired one
  # among them. A feature's options in the array form of `feature` stay in its
  # entry.
  def self.translated(opts)
    table = names
    out = {}
    visit = lambda do |node, prefix, into|
      node.each do |key, value|
        name = prefix.empty? ? key : "#{prefix}.#{key}"
        next if former(name, value, into)
        if value.is_a?(Hash) && !value.empty? && table.names.any? { |n| n.start_with?(name + ".") }
          visit.call(value, name, into)
        elsif (table.byname[name] || {})["active"] != false
          into.call(name, value)
        end
      end
    end
    at = ->(name) { path_of(table.bykey.fetch(name, name)) }
    opts = {} unless opts.is_a?(Hash)
    feature = opts["feature"].is_a?(Array) ? opts["feature"] : nil
    visit.call(opts.reject { |k, _| !feature.nil? && k == "feature" }, "",
      ->(name, value) { place(out, at.call(name), value) })
    unless feature.nil?
      block = path_of("feature") + "."
      entries = feature.map do |item|
        next item unless item.is_a?(Hash) && item["name"].is_a?(String)
        fentry = { "name" => item["name"] }
        own = "#{block}#{item["name"]}."
        into = lambda do |key, value|
          path = at.call(key)
          path.start_with?(own) ? place(fentry, path[own.length..], value) : place(out, path, value)
        end
        visit.call(item.reject { |k, _| k == "name" }, "feature.#{item["name"]}", into)
        fentry
      end
      place(out, path_of("feature"), entries, true)
    end
    out
  end

  # A message naming an option by a former name, renamed as this SDK sets it.
  def self.renamed_text(text)
    table = names
    table.quoted.reduce(text) do |out, name|
      path = table.byname[name]["path"]
      out.gsub(/(?<![\w.$])#{Regexp.escape(name)}(?![\w$])/) { path }
    end
  end

  # A client with features of a test's own, given as `extend`. Where this SDK
  # retires that option, each active one joins the client after construction,
  # at the end of its features, as the constructor would have added it.
  def self.extended_client(opts)
    placed = at_path(opts)
    extend = placed.is_a?(Hash) ? placed["extend"] : nil
    if (ProjectNameUtilities::OPTION["extend"] || {})["retired"].nil? || !extend.is_a?(Array)
      return ProjectNameSDK.new(placed)
    end
    client = ProjectNameSDK.new(placed.reject { |k, _| k == "extend" })
    extend.each do |f|
      active = f.respond_to?(:get_active) ? f.get_active : nil
      client.get_utility.feature_add.call(client.get_root_ctx, f) if active == true
    end
    client
  end

  # The set a client of these options (at their paths) uses. A set is
  # chosen by the values its schemes' slots hold too.
  def self.set_of(opts = nil)
    opts = {} unless opts.is_a?(Hash)
    scope = {}
    sets = ProjectNameConfig.shared_config["sets"] || []
    slots = sets.flat_map { |found| (found["scheme"] || []).flat_map { |s| (s["slot"] || {}).values } }
    (%w[auth.active auth.scheme server.name base] + slots).uniq.each do |id|
      path = path_of(id)
      place(scope, path, walk(opts, path)) if present?(opts, path)
    end
    name = walk(ProjectNameSDK.test(nil, scope).options, path_of("auth.scheme"))
    sets.find { |s| name == s["name"] }
  end

  # The scheme of a set of one that a client of these options uses.
  def self.scheme_of(opts = nil)
    schemes = (set_of(opts) || {})["scheme"] || []
    return nil unless schemes.length == 1
    (ProjectNameConfig.shared_config["schemes"] || []).find { |s| schemes[0]["name"] == s["name"] }
  end

  def self.present?(node, path)
    path.split(".").each do |key|
      return false unless node.is_a?(Hash) && node.key?(key)
      node = node[key]
    end
    true
  end

  # Whether a client of these options would sign.
  def self.signs(opts = nil)
    ((set_of(opts) || {})["scheme"] || []).any? { |s| "hmac" == s["kind"] }
  end

  # The kinds of scheme that place a credential, and those that send it as given.
  PLACING = %w[apikey bearer basic].freeze
  RAW = %w[apikey bearer].freeze

  # A test of where the credential goes needs a scheme of one of `kinds`, sent
  # alone: options whose client would use another set, or that hold the
  # credential of another scheme only, are pinned to the first such scheme
  # placing it where the primary does, each credential at the option of the
  # same slot; nil where there is none.
  def self.keyed(opts = nil, kinds = PLACING)
    opts = {} unless opts.is_a?(Hash)
    sets = ProjectNameConfig.shared_config["sets"] || []
    schemes = ProjectNameConfig.shared_config["schemes"] || []
    set = set_of(opts)
    return opts if set.nil?
    chosen = scheme_of(opts)
    own = chosen.nil? ? set_ids(set) : slot_ids(chosen)
    held = ->(id) { present?(opts, ProjectNameUtilities::OPTION[id]["path"]) }
    given = nil
    unless own.any?(&held)
      given = sets.flat_map { |each| each["scheme"] || [] }
        .find { |s| kinds.include?(s["kind"]) && slot_ids(s).any?(&held) }
    end
    return opts if kinds.include?((chosen || {})["kind"]) && given.nil?
    alone = sets.select { |s| (s["scheme"] || []).length == 1 }.map { |s| s["scheme"][0]["name"] }

    where = ->(s) { ((s || {})["auth"] || {})["in"] || "header" }
    scheme = schemes.find do |s|
      alone.include?(s["name"]) && kinds.include?(s["kind"]) && where.call(s) == where.call(schemes[0])
    end
    return nil if scheme.nil?

    out = copy(opts)
    to = slot_ids(scheme)
    values = (given.nil? ? own : slot_ids(given))
      .map { |id| take(out, ProjectNameUtilities::OPTION[id]["path"].split(".")) }
    place(out, path_of("auth.scheme"), scheme["name"])
    values.each_with_index do |(present, value), i|
      place(out, ProjectNameUtilities::OPTION[to[i]]["path"], value) if present && i < to.length
    end
    out
  end

  # Why a test of where the credential goes skips: no scheme places one alone where
  # the client signs or sends several, or each encodes the key a raw case sends as given.
  UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares no scheme " \
    "placing one alone where its primary does"
  UNRAW = "this SDK declares no scheme sending a key as given where its primary " \
    "places one"

  # A client that would sign is refused while the signer is off, so where this
  # SDK carries the signer these options switch it on, as a caller would.
  def self.signed(opts = nil)
    opts = {} unless opts.is_a?(Hash)
    carried = ProjectNameConfig.shared_config["feature"]
    return opts unless carried.is_a?(Hash) && carried.key?("hmac") && signs(opts)

    feature = opts["feature"].is_a?(Hash) ? opts["feature"] : {}
    hmac = feature["hmac"].is_a?(Hash) ? feature["hmac"] : {}
    opts.merge("feature" => feature.merge("hmac" => hmac.merge("active" => true)))
  end

  # Every endpoint of these operations, entity by entity.
  def self.endpoints(opnames)
    entities = ProjectNameConfig.shared_config["entity"] || {}
    entities.keys.sort.flat_map do |entity|
      opnames.flat_map do |op|
        (((entities[entity]["op"] || {})[op] || {})["points"] || []).map { |point| [entity, op, point] }
      end
    end
  end

  # What this SDK can be asked: its lists and loads, or its writes where it
  # declares neither.
  def self.askable
    reads = endpoints(%w[list load])
    reads.empty? ? endpoints(%w[remove update patch create]) : reads
  end

  # Why a test that calls an operation skips.
  UNCALLED = "this SDK declares no operation to call"

  SAMPLE = { "INTEGER" => 1, "NUMBER" => 1, "BOOLEAN" => true }.freeze

  # What a call has to give an endpoint: each argument it requires, by its
  # type, any other name that chooses the endpoint but one the client sends,
  # and its action.
  def self.needed_args(point)
    declared = point["args"] || {}
    select = point["select"] || {}
    routed = %w[query header cookie].flat_map { |kind| declared[kind] || [] }
    args = {}
    (select["exist"] || []).each do |name|
      args[name] = "x01" unless routed.any? { |arg| name == arg["name"] }
    end
    ((declared["params"] || []) + routed).each do |arg|
      args[arg["name"]] = SAMPLE.fetch(arg["type"].to_s.gsub(/[^A-Z]/, ""), "x01") if arg["reqd"] == true
    end
    args["$action"] = select["$action"] unless select["$action"].nil?
    args
  end

  # The calls of a client that can reach the API, each to be run with what its
  # endpoint needs. An operation the config declares and no accessor answers is
  # an error.
  def self.calls(client)
    found = {}
    client.public_methods(false).each do |accessor|
      next unless accessor.to_s.match?(/\A[A-Z]/)
      ent = begin
        client.public_send(accessor)
      rescue StandardError
        next
      end
      found[ent.get_name] = accessor if ent.respond_to?(:get_name)
    end
    askable.map do |entity, op, point|
      unless found.key?(entity) && client.public_send(found[entity]).respond_to?(op)
        raise "no accessor of this client answers #{entity}.#{op}"
      end
      -> { client.public_send(found[entity]).public_send(op, needed_args(point)) }
    end
  end
end

# Module-level aliases for test convenience.
Runner = ProjectNameTestRunner
Helpers = ProjectNameHelpers
Vs = ProjectNameStruct
