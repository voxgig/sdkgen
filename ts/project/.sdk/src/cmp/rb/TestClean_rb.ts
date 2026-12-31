import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'clean_test.' + target.ext }, () =>
    Content(render(model.const.Name, auth, cleanSkips(model))))
})


function rbstr(s: string): string {
  return JSON.stringify(String(s)).replace(/#\{/g, '\\#{')
}


// The class name carries the project prefix, and every helper sits inside
// it: the target's constant guard reads top-level declarations.
function render(Name: string, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  return `# ${Name} SDK clean test
#
# The canary sweep: every credential slot holds a distinctive value, every
# diagnostic feature this SDK ships is switched on with a capturing sink, a
# real operation runs through every outcome, and every string that leaves
# is searched for the canaries and their encoded forms; a second sweep does
# the same for a body of bytes. With clean off the canary MUST show.

require "minitest/autorun"
require "json"
require "pp"
require "stringio"
require "tempfile"
require_relative "../${Name}_sdk"
require_relative "runner"

class ${Name}CleanTest < Minitest::Test
  # Generated: the credential's wire placement is fixed when the SDK is built.
  AUTH = {
    "suppressed" => ${auth.suppressed},
    "where" => ${rbstr(auth.where)},
    "name" => ${rbstr(auth.name)},
    "basic" => ${auth.basic},
  }.freeze

  # Why no body of bytes is swept, "" where a write sends one, and why no answer is.
  NO_BODY = ${rbstr(skips.body)}
  NO_ANSWER = ${rbstr(skips.answer)}

  # The operations that answer a plain call with text or bytes.
  RAW_ANSWERS = [${skips.raw.map(rbstr).join(', ')}].freeze

  CANARY = {
    "credential" => "CANARY-APIKEY-k9x2m7q4p1",
    "secret" => "CANARY-SECRET-w3e8r5t2y6",
    "header" => "CANARY-HEADER-z1x4c7v0b3",
    "value" => "CANARY-VALUE-n5m8b2v9c4",
    "config" => "CANARY-CONFIG-h6j3k8l2m5",
  }.freeze

  MASK = "[redacted]"

  # encodeURIComponent, the form a query credential travels in.
  def self.pct(value)
    value.gsub(/[^A-Za-z0-9\\-_.!~*'()]/) { |c| c.bytes.map { |b| format("%%%02X", b) }.join }
  end

  # Every other credential record holds a canary of its own, which the client
  # registers by the record's secret flag, wherever the model moves it.
  FILLED = ${Name}Utilities::OPTION.keys.reject do |id|
    ${Name}TestRunner.walk(${Name}TestRunner.credential(CANARY["credential"], CANARY["secret"]),
                           ${Name}TestRunner.setting_path(id)).nil?
  end.freeze
  RECORDS = ${Name}Utilities::OPTION.keys
    .select { |id| ${Name}Utilities::OPTION[id]["active"] == true && ${Name}Utilities::OPTION[id]["secret"] == true }
    .reject { |id| FILLED.include?(id) }
    .each_with_index.map { |id, i| [id, "CANARY-RECORD#{i}-#{id.gsub(/[^A-Za-z0-9]/, "")}-q7w3e1"] }.freeze

  # Every form a canary can travel in.
  FORMS = (CANARY.values.flat_map { |v| [v, [v].pack("m0"), pct(v)] } +
    [["#{CANARY['credential']}:#{CANARY['secret']}"].pack("m0")] +
    RECORDS.flat_map { |_, v| [v, [v].pack("m0"), pct(v)] }).freeze

  # The marker a body of bytes carries.
  CONTENT = "CANARY-CONTENT-b7n3v9x1c5"

  # The marker a response of bytes carries.
  RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0"

  # A secret that the SDK is never told of, which only its field's name gives away.
  FIELD = "CANARY-FIELD-h4g7j2k9l1"

  # A capability URL: another origin's presigned address, with a marker in
  # its path and in a query value.
  CAP_HOST = "files.example.net"
  CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5"
  CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3"
  # What a signed URL states beside its signature, which no mask may hide.
  PLAIN = ["host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"].freeze
  CAPABILITY = "https://#{CAP_HOST}/#{CAP_PATH}/object.bin?sig=#{CAP_SIG}&x0=host&x1=3600" \\
    "&x2=application%2Fx-canary-plain&x3=attachment%3B%20filename%3Dplain.bin"

  CAP_FORMS = [CAP_PATH, CAP_SIG].flat_map { |v| [v, [v].pack("m0"), pct(v)] }.freeze

  # A signing scheme places no credential in the request: its signature is
  # written on the transport's own copy, which no diagnostic reads.
  SIGNS = begin
    set = ${Name}TestRunner.set_of(${Name}TestRunner.credential(CANARY["credential"], CANARY["secret"]))
    !set.nil? && (set["scheme"] || []).all? { |s| "hmac" == s["kind"] }
  end

  # The options the client's set binds, its credential's first.
  KEYS = ${Name}TestRunner.set_ids(${Name}TestRunner.set_of)

  # The values a sweep's client registers. Where the client takes no
  # credential, nothing else registers the credential canary the scenarios quote.
  VALUES = ([CANARY["value"]] + (KEYS.empty? ? [CANARY["credential"]] : [])).freeze

  def self.credential(value, second = nil)
    ${Name}TestRunner.credential(value, second)
  end

  module Sweep
    module_function

    # Minitest's progress dots share stdout, so a suite line starts a line of
    # its own.
    def say(*lines)
      puts "\\n" + lines.join("\\n")
    end

    # Header maps keep the caller's spelling; the assertion should not care.
    def header(map, name)
      return nil unless map.is_a?(Hash)
      map.each { |k, v| return v if k.to_s.downcase == name.downcase }
      nil
    end

    def leaks(text)
      FORMS.select { |f| text.include?(f) }
    end

    def capability_leaks(text)
      CAP_FORMS.select { |f| text.include?(f) }
    end

    # How many of the texts a client masks are ones that the capability URL holds.
    def kept(sdk)
      sdk.get_root_ctx.cleancfg["values"].count { |value| [CAPABILITY, *PLAIN].any? { |held| held.include?(value) } }
    end

    # The forms bytes travel in once copied: a String prints as its text, and
    # a dump of one shows its byte values, hex or base64.
    def content_leaks(text, marker = CONTENT)
      flat = text.b.delete(" \\t\\r\\n")
      found = []
      found << "text" if text.b.include?(marker)
      found << "byte values" if flat.include?(marker.bytes.join(","))
      found << "hex" if flat.downcase.include?(marker.unpack1("H*"))
      found << "base64" if flat.include?([marker].pack("m0"))
      found
    end

    # Every printed form of a value that left the SDK.
    def forms(name, val)
      out = []
      surface(out, name, "json") { JSON.generate(val) }
      surface(out, name, "string") { val.to_s }
      surface(out, name, "inspect") { val.inspect }
      surface(out, name, "pp") { PP.pp(val, +"") }
      if val.is_a?(Exception)
        surface(out, name, "message") { val.message.to_s }
        surface(out, name, "full") { val.full_message(highlight: false) }
        surface(out, name, "ivars") do
          val.instance_variables.map { |v| [v, val.instance_variable_get(v)] }.inspect
        end
      end
      out
    end

    def surface(out, name, kind)
      out << { "name" => "#{name}:#{kind}", "text" => yield.to_s }
    rescue StandardError
      nil
    end

    def response(status, data, headers = nil)
      h = { "content-type" => "application/json" }.merge(headers || {})
      {
        "status" => status,
        "statusText" => status < 400 ? "OK" : "ERR",
        "headers" => h,
        "json" => -> { data },
        "body" => JSON.generate(data),
      }
    end

    # A response under the type it declares, as the default transport hands one
    # on: read into text, and marked where it did not read as JSON. Bytes unless
    # the caller says what it holds.
    def text_response(status, type, text = RESPONSE)
      unreadable = false
      data = begin
        JSON.parse(text)
      rescue JSON::ParserError
        unreadable = true
        nil
      end
      {
        "status" => status,
        "statusText" => status < 400 ? "OK" : "ERR",
        "headers" => { "content-type" => type },
        "json" => -> { data },
        "body" => text.b,
        "unreadable" => unreadable,
      }
    end
  end

  # Each text states the canary in a field that a cleaned structure masks by name.
  ANSWERS = {
    "json" => ["application/json", %({ "id":"i1", "access_token" : "#{FIELD}", "size": 12345678901234567890 })],
    "nested" => ["application/json", JSON.generate("id" => "i1", "note" => JSON.generate("password" => FIELD))],
    "events" => ["text/event-stream", %(data: {"token":"#{FIELD}"}\\n\\ndata: {"id":"i1"}\\n)],
    "lines" => ["application/json", %({"id":"i1"}\\n{"apikey":"#{FIELD}"}\\n)],
    "cut" => ["application/json", %({"id":"i1","access_token":"#{FIELD})],
  }.freeze

  # Captures the serialised context from inside the pipeline: what a hook
  # author would hand to a logger.
  class CaptureFeature < ${Name}BaseFeature
    def initialize(sinks)
      super()
      @name = "capture"
      @version = "0.0.1"
      @active = true
      @sinks = sinks
    end

    def PreRequest(ctx); @sinks.concat(Sweep.forms("ctx@PreRequest", ctx)); end
    def PreResponse(ctx); @sinks.concat(Sweep.forms("ctx@PreResponse", ctx)); end

    # The SDK's own error as a hook reads it, which an observability feature
    # logs.
    def PreUnexpected(ctx)
      @sinks.concat(Sweep.forms("ctx@PreUnexpected", ctx))
      err = ctx.ctrl.err
      @sinks.concat(Sweep.forms("ctrl.err@PreUnexpected", err)) if err.is_a?(${Name}Error)
    end
  end

  # Asks each call, once it has its answer, whether it hides the plain words.
  class PlainFeature < ${Name}BaseFeature
    def initialize(seen)
      super()
      @name = "plain"
      @version = "0.0.1"
      @active = true
      @seen = seen
    end

    def PreResponse(ctx)
      @seen << ctx.utility.clean.call(ctx, PLAIN.join(" "))
    end
  end

  # Captures the request data as a hook would log it, before the spec exists
  # and after: the other place a raw body sits, and the only one an IO does.
  class RequestDataFeature < ${Name}BaseFeature
    def initialize(sinks)
      super()
      @name = "reqdata"
      @version = "0.0.1"
      @active = true
      @sinks = sinks
    end

    def PreSpec(ctx); take("reqdata@PreSpec", ctx); end
    def PreRequest(ctx); take("reqdata@PreRequest", ctx); end

    def take(name, ctx)
      @sinks.concat(Sweep.forms(name, ctx.utility.clean.call(ctx, ctx.reqdata)))
    end
  end

  # A feature that raises from inside the pipeline, quoting the request it
  # saw: an error make_error never handled.
  class ThrowFeature < ${Name}BaseFeature
    def initialize(response = true, unexpected = false)
      super()
      @name = "throwhook"
      @version = "0.0.1"
      @active = true
      @response = response
      @unexpected = unexpected
    end

    def PreResponse(ctx)
      raise "hook saw #{ctx.spec.inspect}" if @response
    end

    # Fires in make_error, and in the catch path before its cleaning.
    def PreUnexpected(ctx)
      raise "hook saw #{ctx.spec.inspect}" if @unexpected
    end
  end

  # A stream that succeeds, so the pipeline's terminal step never runs.
  class StreamOkFeature < ${Name}BaseFeature
    def initialize
      super()
      @name = "streamok"
      @version = "0.0.1"
      @active = true
    end

    def PreDone(ctx)
      data = ctx.result.resdata
      ctx.result.stream = (data.is_a?(Array) ? data : (data.nil? ? [] : [data])).each
    end
  end

  # A feature that hands the caller the stream it was given.
  class StreamFeature < ${Name}BaseFeature
    def initialize(stream)
      super()
      @name = "streamed"
      @version = "0.0.1"
      @active = true
      @stream = stream
    end

    def PreDone(ctx)
      ctx.result.stream = @stream
    end
  end

  class CaptureLogger
    def initialize(sinks)
      @sinks = sinks
    end

    def puts(line)
      @sinks << { "name" => "log", "text" => line.to_s }
    end
  end

  # Each scenario answers the transport's [response, err] pair.
  SCENARIOS = [
    ["ok", ->(_url, _fd) {
      [Sweep.response(200, { "id" => "i1", "name" => "n1" },
        { "x-session-token" => "RESP-TOKEN-a1b2c3d4e5" }), nil]
    }],
    ["notfound", ->(_url, _fd) { [Sweep.response(404, { "error" => "no such record" }), nil] }],
    ["server", ->(_url, _fd) { [Sweep.response(500, { "error" => "boom" }), nil] }],
    # The URL of a client whose key goes in the query.
    ["transport", ->(url, _fd) {
      [nil, RuntimeError.new("socket hang up (URL was: \\"#{url}?key=#{CANARY['credential']}\\")")]
    }],
    # The SDK's own error, its code quoting a registered value.
    ["coded", ->(_url, _fd) { [nil, ${Name}Error.new("coded failure", code: "denied_#{CANARY['credential']}")] }],
    ["notjson", ->(_url, _fd) {
      [{
        "status" => 200, "statusText" => "OK", "headers" => {},
        "json" => -> { raise "Unexpected token < in JSON" },
        "body" => "<html>",
      }, nil]
    }],
  ].freeze

  VARIANTS = [
    ["throw", -> { {} }],
    ["explain", -> { { "explain" => {} } }],
    ["nothrow", -> { { "throw" => false, "explain" => {} } }],
  ].freeze

  # True when this SDK was generated with the named feature.
  def has_feature?(name)
    f = ${Name}Config.shared_config["feature"]
    f.is_a?(Hash) && !f[name].nil?
  end

  # Offline, as every generated suite is: test mode resolves a required server
  # variable to test-<name>, and with the test feature off the scenario's own
  # transport answers.
  def offline(opts)
    if has_feature?("test")
      feature = (opts["feature"] || {}).dup
      feature["test"] = { "active" => false }.merge(feature["test"] || {})
      opts = opts.merge("feature" => feature)
    end
    opts.merge("test" => { "active" => true })
  end

  def credential(value, second = nil)
    ${Name}CleanTest.credential(value, second)
  end

  # A client the sweep cannot build leaves nothing swept: a harness error, not a leak.
  def construct(opts)
    ${Name}TestRunner.extended_client(offline(opts))
  rescue StandardError => e
    raise "clean harness: the client could not be constructed, so nothing was swept: #{e.message}"
  end

  # Every diagnostic feature this SDK ships, each with a capturing sink.
  def diagnostics(sinks)
    capture = ->(name) { ->(rec) { sinks.concat(Sweep.forms(name, rec)) } }
    feature = {}
    feature["log"] = { "active" => true, "logger" => CaptureLogger.new(sinks) } if has_feature?("log")
    feature["debug"] = { "active" => true, "trace" => true, "sink" => capture.call("debug") } if has_feature?("debug")
    feature["audit"] = { "active" => true, "sink" => capture.call("audit") } if has_feature?("audit")
    feature["telemetry"] = { "active" => true, "exporter" => capture.call("telemetry") } if has_feature?("telemetry")
    feature["cost"] = { "active" => true, "sink" => capture.call("cost") } if has_feature?("cost")
    feature["metrics"] = { "active" => true } if has_feature?("metrics")
    feature["clienttrack"] = { "active" => true } if has_feature?("clienttrack")
    feature["retry"] = { "active" => true, "count" => 1, "delay" => { "min" => 0 } } if has_feature?("retry")
    feature
  end

  def make_sdk(scenario, sinks, cleanopts = nil, extra = [], auth = nil)
    respond = scenario[1]
    opts = credential(CANARY["credential"], CANARY["secret"]).merge(
      "headers" => { "X-Custom-Token" => CANARY["header"] },
      "clean" => { "values" => VALUES }.merge(cleanopts || {}),
      "feature" => diagnostics(sinks),
      "extend" => [CaptureFeature.new(sinks)] + extra,
      "utility" => { "fetcher" => ->(_ctx, url, fetchdef) { respond.call(url, fetchdef) } },
    )
    RECORDS.each { |id, value| ${Name}TestRunner.place(opts, ${Name}TestRunner.setting_path(id), value) }
    opts["auth"] = auth unless auth.nil?
    construct(opts)
  end

  # An entity accessor is a capitalised client method whose result answers
  # get_name, as the feature corpus runner finds them.
  def accessors(plain)
    found = {}
    plain.public_methods(false).each do |m|
      name = m.to_s
      next unless name[0] =~ /[A-Z]/
      ent = begin
        plain.public_send(m)
      rescue StandardError
        next
      end
      next unless ent.respond_to?(:get_name)
      found[ent.get_name.to_s] = name
    end
    found
  end

  # The first operation that completes against a plain 200: with no
  # arguments, else with every path parameter its points declare filled in.
  # With data asked for, the first whose answer the SDK reads.
  def usable_op(data = false)
    plain = construct(credential(CANARY["credential"]).merge(
      "utility" => { "fetcher" => ->(_ctx, _url, _fd) { [Sweep.response(200, { "id" => "i1" }), nil] } },
    ))

    found = accessors(plain)

    entities = ${Name}Config.shared_config["entity"] || {}
    found.keys.sort.each do |entname|
      accessor = found[entname]
      %w[list load create update patch remove].each do |op|
        next unless plain.public_send(accessor).respond_to?(op)
        filled = {}
        points = entities.dig(entname, "op", op, "points")
        next if data && RAW_ANSWERS.include?("#{entname}.#{op}")
        (points.is_a?(Array) ? points : []).each do |point|
          params = point.is_a?(Hash) ? point.dig("args", "params") : nil
          (params.is_a?(Array) ? params : []).each do |p|
            filled[p["name"]] = "p1" if p.is_a?(Hash) && p["name"].is_a?(String)
          end
        end
        [{}, filled].each do |match|
          plain.public_send(accessor).public_send(op, match.dup, {})
          return { "accessor" => accessor, "op" => op, "match" => match }
        rescue StandardError
          next
        end
      end
    end
    nil
  end

  # The first operation with a point that is wanted, with all that a call on that
  # point needs filled in, and that point.
  def point_op
    plain = construct(credential(CANARY["credential"]))
    found = accessors(plain)
    entities = ${Name}Config.shared_config["entity"] || {}
    found.keys.sort.each do |entname|
      ops = entities.dig(entname, "op")
      (ops.is_a?(Hash) ? ops.keys.sort : []).each do |op|
        next unless plain.public_send(found[entname]).respond_to?(op)
        points = ops[op].is_a?(Hash) ? ops[op]["points"] : nil
        (points.is_a?(Array) ? points : []).each do |point|
          next unless point.is_a?(Hash) && yield(point, op)
          match = call_args(point)
          action = point.dig("select", "$action")
          match["$action"] = action unless action.nil?
          return { "accessor" => found[entname], "op" => op, "match" => match, "point" => point }
        end
      end
    end
    nil
  end

  # A write that sends a raw body the model marks binary.
  def binary_op
    point_op do |point, op|
      body = point["body"]
      %w[create patch update].include?(op) && body.is_a?(Hash) && body["kind"] == "raw" && body["binary"] == true
    end
  end

  # One whose answer hands out a link to a file.
  def link_op
    point_op { |point, _op| point["links"].is_a?(Array) }
  end

  # An answer that holds the link wherever the point says one stands, in the
  # record its response transform takes.
  def handed(target, status)
    record = { "id" => "i1" }
    headers = {}
    target["point"]["links"].each do |link|
      if link["url"].start_with?("header:")
        # Another URL than the record's, which its mask would hide.
        headers[link["url"].delete_prefix("header:")] = CAPABILITY.sub(CAP_HOST, "other.example.net")
      else
        ${Name}TestRunner.place(record, link["url"], CAPABILITY)
      end
    end
    body = target["op"] == "list" ? [record] : record
    at = target["point"].dig("transform", "res").to_s[/\\A\`body\\.(.+)\`\\z/, 1]
    unless at.nil?
      whole = {}
      ${Name}TestRunner.place(whole, at, body)
      body = whole
    end
    Sweep.response(status, body, headers)
  end

  # The entity that a call resolves to is the caller's data, not a diagnostic.
  def diagnostic(sinks)
    sinks.reject { |s| s["name"].start_with?("result:") }
  end

  # Skips a sweep of a body of bytes, where no write sends one.
  def skip_body
    refute_equal "", NO_BODY, "a write of this SDK sends a binary body, and no accessor reaches it"
    skip NO_BODY
  end

  # Every value this SDK accepts as a raw body. An IO is read once, so each
  # run is handed its own.
  def with_carriers
    Tempfile.create("clean-content") do |file|
      file.binmode
      file.write(CONTENT)
      file.flush
      opened = []
      begin
        yield({
          "String" => -> { CONTENT.dup },
          "binary String" => -> { CONTENT.b },
          "StringIO" => -> { StringIO.new(CONTENT.b) },
          "File" => -> { opened << File.open(file.path, "rb"); opened.last },
        })
      ensure
        opened.each(&:close)
      end
    end
  end

  def drive(sdk, target, ctrl, sinks, data = {})
    # A caller may keep the record it passed rather than read ctrl["explain"].
    held = ctrl["explain"]
    entity = sdk.public_send(target["accessor"])
    out = nil
    err = nil
    begin
      out = entity.public_send(target["op"], target["match"].merge(data), ctrl)
    rescue StandardError => e
      err = e
    end
    sinks.concat(Sweep.forms("error", err)) unless err.nil?
    sinks.concat(Sweep.forms("result", out)) unless out.nil?
    # Raw, as a caller copying the match into another query reads it.
    sinks.concat(Sweep.forms("match", entity.match_get))
    sinks.concat(Sweep.forms("explain", ctrl["explain"])) unless ctrl["explain"].nil?
    sinks.concat(Sweep.forms("explain:held", held)) unless held.nil? || held.equal?(ctrl["explain"])
    err
  end

  def test_no_credential_leaves_the_sdk_in_any_form
    target = usable_op
    skip "no operation of this SDK completes against a plain 200; nothing to sweep" if target.nil?

    sinks = []
    errors = {}
    explains = {}

    SCENARIOS.each do |scenario|
      VARIANTS.each do |vname, make_ctrl|
        sdk = make_sdk(scenario, sinks)
        ctrl = make_ctrl.call
        err = drive(sdk, target, ctrl, sinks)
        key = "#{scenario[0]}/#{vname}"
        errors[key] = err unless err.nil?
        explains[key] = ctrl["explain"] unless ctrl["explain"].nil?
        sinks.concat(Sweep.forms("sdk", sdk))
        sinks.concat(Sweep.forms("retry", sdk.instance_variable_get(:@_retry)))
      end
    end

    # A name given at run time replaces the declared one: the match leaves
    # out whichever name prepare_auth placed. A set of several schemes
    # takes no name.
    if ((${Name}TestRunner.set_of || {})["scheme"] || []).length < 2
      drive(make_sdk(SCENARIOS[0], sinks, nil, [], { "name" => "zzcred" }), target, {}, sinks)
    end

    # A credential mistyped as a map is rejected by validation, whose
    # message quotes the value it rejected.
    (KEYS.empty? ? [] : [{ "clean" => { "values" => [CANARY["value"]] } }, {}]).each do |cleanblock|
      rejected = nil
      begin
        ${Name}SDK.new(${Name}TestRunner.at_path(
          offline(credential({ "value" => CANARY["credential"] }).merge(cleanblock))))
      rescue StandardError => e
        rejected = e
      end
      refute_nil rejected, "a credential mistyped as a map should be rejected"
      sinks.concat(Sweep.forms("rejected", rejected))
    end

    # An error a feature hook raises, quoting the request, skips make_error.
    # The variant raising only in PreUnexpected reaches make_error's own
    # firing through a 404.
    hooked = nil
    [[SCENARIOS[0], ThrowFeature.new], [SCENARIOS[0], ThrowFeature.new(true, true)],
     [SCENARIOS[1], ThrowFeature.new(false, true)]].each do |scenario, hook|
      hooked = make_sdk(scenario, sinks, nil, [hook])
      refute_nil drive(hooked, target, { "explain" => {} }, sinks), "the throwing hook should fail the operation"
    end

    # Iterating a stream runs inside the same catch path as the operation,
    # and the explain record the caller passed is cleaned however it ends;
    # what the caller's own block raises passes through as it was raised.
    stream = ->(extra, explain = {}) {
      make_sdk(SCENARIOS[0], sinks, nil, extra).public_send(target["accessor"])
        .stream(target["op"], { "reqmatch" => target["match"].dup }, { "ctrl" => { "explain" => explain } })
    }
    failing = Enumerator.new { |_y| raise "stream saw #{CANARY['credential']}" }
    [["stream", [StreamFeature.new(failing)]], ["stream-ok", [StreamOkFeature.new]],
     ["stream-plain", []]].each do |name, extra|
      explain = {}
      streamerr = nil
      begin
        stream.call(extra, explain).each { |_item| }
      rescue StandardError => e
        streamerr = e
      end
      assert_equal name == "stream", !streamerr.nil?, "#{name}: only the failing stream raises"
      sinks.concat(Sweep.forms(name, streamerr)) unless streamerr.nil?
      refute_empty explain, "#{name}: the explain record was not filled"
      sinks.concat(Sweep.forms("#{name}:explain", explain))
    end
    mine = RuntimeError.new("caller saw #{CANARY['credential']}")
    got = begin
      stream.call([StreamFeature.new([1].each)]).each { |_item| raise mine }
    rescue StandardError => e
      e
    end
    assert_same mine, got, "the caller's own error should leave the stream as raised"

    # A registered value used as a property name is masked; names that
    # mask alike are all kept.
    named = hooked.get_utility.clean.call(hooked.get_root_ctx,
      { CANARY["header"] => 1, CANARY["value"] => 2, "plain" => 3 })
    assert_equal({ MASK => 1, "#{MASK}#1" => 2, "plain" => 3 }, named)
    sinks.concat(Sweep.forms("named", named))

    # The generated config's own clean block is read beside the caller's,
    # and is not changed by it. In test mode, where a required option is not
    # asked for.
    util = hooked.get_utility
    cfgclean = { "keys" => ["zzsens"], "values" => [CANARY["config"]] }
    cfgctx = util.make_context.call({
      "utility" => util,
      "config" => { "options" => ${Name}TestRunner.at_path({ "clean" => cfgclean }) },
      "options" => ${Name}TestRunner.at_path({
        "clean" => { "values" => [CANARY["value"]] }, "test" => { "active" => true } }),
    }, nil)
    cfgctx.options = util.make_options.call(cfgctx)
    seeded = util.clean.call(cfgctx, "config #{CANARY['config']} caller #{CANARY['value']}")
    sinks << { "name" => "config-clean", "text" => seeded.to_s }
    assert_equal "config #{MASK} caller #{MASK}", seeded
    assert_equal({ "my_zzsens" => MASK, "other" => "y" },
      util.clean.call(cfgctx, { "my_zzsens" => "x", "other" => "y" }))
    assert_equal({ "keys" => ["zzsens"], "values" => [CANARY["config"]] }, cfgclean)

    # With no clean option at all, the schema defaults still apply.
    bare = construct(credential(CANARY["credential"], CANARY["secret"]).merge(
      "headers" => { "X-Custom-Token" => CANARY["header"] },
      "utility" => { "fetcher" => ->(_ctx, url, fetchdef) { SCENARIOS[1][1].call(url, fetchdef) } },
    ))
    refute_nil drive(bare, target, { "explain" => {} }, sinks), "the 404 should fail"

    # A feature's name is not a field name: only the sensitive names inside
    # its settings register. Seeded records keyed by entity name and id are
    # not read, and nor are rbac's rules, keyed by entity and operation names.
    featured = construct(credential(CANARY["credential"]).merge(
      "feature" => {
        "zzsecrets" => { "active" => false, "kind" => "PLAINSETTING-q8w2e4r6" },
        "zzfeat" => { "active" => false, "apitoken" => "FEATTOKEN-z9y8x7w6" },
        "rbac" => { "active" => false, "rules" => { "zztoken.load" => "PLAINRULE-k7j5h3g1" } },
        "test" => { "active" => false, "entity" => {
          "zztoken" => { "ZZTOKEN01" => { "note" => "PLAINRECORD-t5r3e1w9" } } } },
      },
    ))
    fclean = featured.get_utility.clean
    fplain = fclean.call(featured.get_root_ctx, "kind PLAINSETTING-q8w2e4r6")
    ftoken = fclean.call(featured.get_root_ctx, "token FEATTOKEN-z9y8x7w6")
    frecord = fclean.call(featured.get_root_ctx, "record PLAINRECORD-t5r3e1w9")
    frule = fclean.call(featured.get_root_ctx, "rule PLAINRULE-k7j5h3g1")

    # The clean registry holds every credential in plain form, and is no option.
    held = ${Name}TestRunner.at_home(construct(credential(CANARY["credential"])).options)
    heldjson = JSON.generate(held) rescue held.inspect
    assert_equal CANARY["credential"], ${Name}TestRunner.walk(held, KEYS[0]) unless KEYS.empty?
    assert_equal [], Sweep.leaks(heldjson.sub(CANARY["credential"].to_json, "")),
      "options carries a credential beyond the option the caller set: #{heldjson}"

    leaked = sinks
      .map { |s| [s["name"], Sweep.leaks(s["text"])] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: swept #{sinks.length} surface(s), #{leaked.length} leak(s)"
    Sweep.say "clean: #{RECORDS.length} other credential record(s) carried a canary" +
      (RECORDS.empty? ? "" : ": " + RECORDS.map { |id, _| ${Name}TestRunner.path_of(id) }.join(", "))

    assert_equal 0, leaked.length, "credential leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.join("; ")

    # The positive half: the slot the credential travelled in is masked,
    # and an unregistered token in a response header is masked by name.
    notfound = errors["notfound/throw"]
    refute_nil notfound, "the 404 scenario must raise"
    assert_equal 404, notfound.status
    unless AUTH["suppressed"] || SIGNS
      spec = notfound.spec.is_a?(Hash) ? notfound.spec : {}
      if AUTH["where"] == "query"
        assert_equal MASK, Sweep.header(spec["query"], AUTH["name"])
      elsif AUTH["where"] == "cookie"
        cookie = Sweep.header(spec["headers"], "cookie").to_s
        assert cookie.include?(MASK), "cookie: #{cookie}"
      else
        got = Sweep.header(spec["headers"], AUTH["name"]).to_s
        assert got.end_with?(MASK), "#{AUTH['name']}: #{got}"
      end
    end
    assert_equal MASK, Sweep.header(notfound.spec["headers"], "x-custom-token")

    coded = errors["coded/throw"]
    assert coded.is_a?(${Name}Error) && coded.code == "denied_#{MASK}", coded.inspect

    if has_feature?("retry")
      retried = make_sdk(SCENARIOS[3], [])
      drive(retried, target, {}, [])
      kept = retried.instance_variable_get(:@_retry)["retries"][0]["error"]
      assert kept.include?("?key=#{MASK}"), "the retry record reads: #{kept}"
    end

    assert_equal "kind PLAINSETTING-q8w2e4r6", fplain
    assert_equal "token #{MASK}", ftoken
    assert_equal "record PLAINRECORD-t5r3e1w9", frecord
    assert_equal "rule PLAINRULE-k7j5h3g1", frule

    explained = explains["ok/explain"] || {}
    refute_nil explained["result"], "the explain record should carry the result"
    assert_equal MASK, Sweep.header(explained["result"]["headers"], "x-session-token")
  end

  def test_the_sweep_can_see_a_leak_clean_switched_off_shows_the_credential
    target = usable_op
    skip "no operation of this SDK completes against a plain 200; nothing to sweep" if target.nil?

    sinks = []
    sdk = make_sdk(SCENARIOS[1], sinks, { "active" => false })
    err = drive(sdk, target, {}, sinks)
    refute_nil err

    # Explaining a failure must not cost it its error.
    explained = drive(make_sdk(SCENARIOS[1], [], { "active" => false }), target, { "explain" => {} }, [])
    assert_equal err.message, explained&.message, "with clean off, explain lost the error"

    leaked = sinks.select { |s| !Sweep.leaks(s["text"]).empty? }
    assert !leaked.empty?, "with clean off, nothing showed the canary: the sweep is blind"

    unless AUTH["suppressed"] || SIGNS
      # With clean off the spec is the live object; its default print shows
      # every field.
      text = err.spec.inspect
      # Of two schemes that share a name, only the later one's value goes out.
      given = [CANARY["credential"], CANARY["secret"], *RECORDS.map(&:last),
               ["#{CANARY['credential']}:#{CANARY['secret']}"].pack("m0")]
      assert given.any? { |v| text.include?(v) }, "the raw spec should carry the credential when clean is off"
    end
  end

  # A clean setting is configuration, not a credential, wherever the model
  # places it: a list of key names is not masked for holding one.
  def test_a_clean_setting_registers_nothing_where_the_model_places_it
    util = ${Name}Utility.new
    ctx = util.make_context.call({
      "utility" => util,
      "config" => { "options" => {} },
      "options" => ${Name}TestRunner.at_path({ "clean" => { "keys" => ["key", "pass"] } }),
    }, nil)
    ctx.options = util.make_options.call(ctx)
    assert_equal "a key,pass b", util.clean.call(ctx, "a key,pass b")
    assert_equal({ "pass" => MASK }, util.clean.call(ctx, { "pass" => "v" }))
  end

  def test_no_body_of_bytes_leaves_the_sdk_in_any_form
    target = binary_op
    skip_body if target.nil?

    sinks = []
    names = []
    given = {}
    sent = {}
    errors = {}
    explains = {}

    with_carriers do |carriers|
      names = carriers.keys
      carriers.each do |carrier, make|
        SCENARIOS.first(4).each do |sname, respond|
          VARIANTS.each do |vname, make_ctrl|
            key = "#{carrier}/#{sname}/#{vname}"
            # The transport is where the bytes are meant to arrive, whole.
            seen = [sname, ->(url, fetchdef) {
              sent[key] = fetchdef["body"]
              respond.call(url, fetchdef)
            }]
            sdk = make_sdk(seen, sinks, nil, [RequestDataFeature.new(sinks)])
            ctrl = make_ctrl.call
            given[key] = make.call
            err = drive(sdk, target, ctrl, sinks, { "$body" => given[key] })
            errors[key] = err unless err.nil?
            explains[key] = ctrl["explain"] unless ctrl["explain"].nil?
            sinks.concat(Sweep.forms("sdk", sdk))
          end
        end
      end
    end

    leaked = sinks
      .map { |s| [s["name"], Sweep.content_leaks(s["text"])] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: content swept #{sinks.length} surface(s), #{leaked.length} leak(s)"

    assert_equal 0, leaked.length, "a body of bytes leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.uniq.join("; ")

    # The request itself is untouched: what the transport was handed is the body.
    names.each do |carrier|
      body = sent["#{carrier}/notfound/throw"]
      refute_nil body, "#{carrier}: the transport was not handed a body"
      assert_equal CONTENT.b, body.to_s.b, "#{carrier}: the transport was handed something else"
    end

    # The positive half: where the body was, what describes it now is. An IO
    # is read into the spec before the first attempt, so there it is bytes.
    media = target["point"]["body"]["media"]
    desc = { "binary$" => "bytes", "size" => CONTENT.bytesize, "type" => media }
    stream = { "binary$" => "stream", "type" => media }
    names.each do |carrier|
      failed = errors["#{carrier}/notfound/throw"]
      refute_nil failed, "#{carrier}: the 404 scenario must raise"
      assert_equal desc, failed.spec["body"], "#{carrier}: the thrown spec"
      explained = explains["#{carrier}/ok/explain"] || {}
      assert_equal desc, explained.dig("spec", "body"), "#{carrier}: the explain record"
      # The explained fetch keeps the size of what was sent, never the body.
      fetched = explained["fetchdef"] || {}
      refute fetched.key?("body"), "#{carrier}: the explained fetch definition keeps the body"
      assert_equal CONTENT.bytesize, fetched["bodySize"], "#{carrier}: the explained fetch definition"

      # The sources lifted from the request data hold what the caller gave:
      # an IO is a stream there, and an equal copy of the bytes is the body
      # wherever it sits.
      ctx = failed.ctx
      body = given["#{carrier}/notfound/throw"]
      held = ctx.utility.clean.call(ctx, { "sources" => ctx.sources, "copy" => CONTENT.b })
      assert_equal body.is_a?(String) ? desc : stream, held["sources"]["$body"],
        "#{carrier}: the request data"
      assert_equal desc, held["copy"], "#{carrier}: an equal copy"
      assert_same body, ctx.sources["$body"], "#{carrier}: the live request data"
      refute ctx.reqdata.key?("$body"), "#{carrier}: the body is lifted out of the request data"
    end
  end

  def test_the_sweep_can_see_a_body_clean_switched_off_shows_the_bytes
    target = binary_op
    skip_body if target.nil?

    with_carriers do |carriers|
      carriers.each do |carrier, make|
        sinks = []
        sdk = make_sdk(SCENARIOS[1], sinks, { "active" => false })
        err = drive(sdk, target, {}, sinks, { "$body" => make.call })
        refute_nil err, "#{carrier}: the 404 scenario must raise"
        leaked = sinks.select { |s| !Sweep.content_leaks(s["text"]).empty? }
        assert !leaked.empty?, "#{carrier}: with clean off, nothing showed the bytes: the sweep is blind"
      end
    end
  end

  def test_no_response_of_bytes_leaves_the_sdk_in_any_form
    target = usable_op(true)
    skip NO_ANSWER if target.nil?

    sinks = []
    errors = {}

    [200, 404, 500].each do |status|
      VARIANTS.each do |vname, make_ctrl|
        scenario = ["bytes", ->(_url, _fd) { [Sweep.text_response(status, "audio/wav"), nil] }]
        sdk = make_sdk(scenario, sinks)
        err = drive(sdk, target, make_ctrl.call, sinks)
        errors["#{status}/#{vname}"] = err unless err.nil?
        sinks.concat(Sweep.forms("sdk", sdk))
      end
    end

    leaked = sinks
      .map { |s| [s["name"], Sweep.content_leaks(s["text"], RESPONSE)] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: response swept #{sinks.length} surface(s), #{leaked.length} leak(s)"

    assert_equal 0, leaked.length, "a response of bytes leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.uniq.join("; ")

    # The failure still names what it could not read.
    failed = errors["200/throw"]
    refute_nil failed, "a response of bytes must fail the operation"
    assert_equal "response_content_type", failed.code
    assert failed.message.to_s.include?("audio/wav"), "the error does not name the type: #{failed.message}"
  end

  # With clean off the live response prints as an opaque object, so the
  # control is the same body under a text type, which clean leaves alone.
  def test_the_sweep_can_see_a_response_a_text_one_shows_its_body
    target = usable_op(true)
    skip NO_ANSWER if target.nil?

    sinks = []
    scenario = ["text", ->(_url, _fd) { [Sweep.text_response(200, "text/plain"), nil] }]
    err = drive(make_sdk(scenario, sinks), target, {}, sinks)
    refute_nil err, "a body that is not JSON must fail the operation"
    leaked = sinks.select do |s|
      s["name"].start_with?("ctx@PreResponse") && !Sweep.content_leaks(s["text"], RESPONSE).empty?
    end
    assert !leaked.empty?, "nothing showed the body of a text response: the sweep is blind"
  end

  def test_no_field_of_an_answer_leaves_the_sdk_in_its_text
    target = usable_op(true)
    skip NO_ANSWER if target.nil?

    sinks = []
    texts = {}

    ANSWERS.each do |name, answer|
      [200, 404].each do |status|
        VARIANTS.each do |_vname, make_ctrl|
          sdk = make_sdk([name, ->(_url, _fd) { [Sweep.text_response(status, *answer), nil] }], sinks)
          ctrl = make_ctrl.call
          drive(sdk, target, ctrl, sinks)
          kept = ctrl.dig("explain", "result")
          texts["#{name}/#{status}"] = kept["text"] unless kept.nil?
        end
      end
    end

    left = diagnostic(sinks)
    leaked = left
      .map { |s| [s["name"], Sweep.content_leaks(s["text"], FIELD)] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: answer swept #{left.length} surface(s), #{leaked.length} leak(s)"

    assert_equal 0, leaked.length, "a field of an answer leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.uniq.join("; ")

    # The rest of the text is kept as the server wrote it.
    [200, 404].each do |status|
      assert_equal ANSWERS["json"][1].sub(FIELD, MASK), texts["json/#{status}"]
    end
  end

  def test_the_sweep_can_see_a_field_clean_switched_off_shows_it
    target = usable_op(true)
    skip NO_ANSWER if target.nil?

    ANSWERS.each do |name, answer|
      sinks = []
      sdk = make_sdk([name, ->(_url, _fd) { [Sweep.text_response(404, *answer), nil] }], sinks, { "active" => false })
      drive(sdk, target, { "explain" => {} }, sinks)
      leaked = sinks.select { |s| !Sweep.content_leaks(s["text"], FIELD).empty? }
      assert !leaked.empty?, "#{name}: with clean off, nothing showed the field: the sweep is blind"
    end
  end

  def test_no_link_to_a_file_leaves_the_sdk_in_any_form
    target = link_op
    if target.nil?
      Sweep.say "clean: link skipped, no answer of this SDK hands out a link to a file",
        "clean: link swept 0 surface(s), 0 leak(s)"
      skip "no answer of this SDK hands out a link to a file; nothing to sweep"
    end

    sinks = []
    kept = 0

    [200, 404].each do |status|
      VARIANTS.each do |_vname, make_ctrl|
        sdk = make_sdk(["link", ->(_url, _fd) { [handed(target, status), nil] }], sinks)
        drive(sdk, target, make_ctrl.call, sinks)
        sinks.concat(Sweep.forms("sdk", sdk))
        kept += Sweep.kept(sdk)
      end
    end

    left = diagnostic(sinks)
    leaked = left
      .map { |s| [s["name"], Sweep.capability_leaks(s["text"])] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: link swept #{left.length} surface(s), #{leaked.length} leak(s)"

    assert_equal 0, leaked.length, "a link to a file leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.uniq.join("; ")
    assert_equal 0, kept, "a client kept what a link holds after its call"
  end

  def test_the_sweep_can_see_a_link_clean_switched_off_shows_it
    target = link_op
    skip "no answer of this SDK hands out a link to a file; nothing to sweep" if target.nil?

    sinks = []
    sdk = make_sdk(["link", ->(_url, _fd) { [handed(target, 200), nil] }], sinks, { "active" => false })
    drive(sdk, target, { "explain" => {} }, sinks)
    leaked = diagnostic(sinks).select { |s| !Sweep.capability_leaks(s["text"]).empty? }
    assert !leaked.empty?, "with clean off, nothing showed the link: the sweep is blind"
  end

  # Every transfer this SDK can make: a slot's read and a slot's write, a slot
  # as the generator defines it, with what a call on its point needs. An
  # unnamed upload beside no unnamed load is no slot: it is a session's
  # append, or a plain operation's body.
  def binary_slots
    plain = construct(credential(CANARY["credential"]))
    found = accessors(plain)
    entities = ${Name}Config.shared_config["entity"] || {}
    out = []
    found.keys.sort.each do |entname|
      next unless plain.public_send(found[entname]).respond_to?(:binary)
      ops = entities.dig(entname, "op")
      next unless ops.is_a?(Hash)
      reads = []
      writes = []
      %w[load update patch create].each do |op|
        points = ops[op].is_a?(Hash) ? ops[op]["points"] : nil
        (points.is_a?(Array) ? points : []).each do |point|
          next unless point.is_a?(Hash) && point["active"] != false
          res = point["response"]
          body = point["body"]
          slot = point.dig("select", "$action").to_s
          read = op == "load" && res.is_a?(Hash) && res["kind"] == "raw" && res["binary"] == true &&
            !reads.include?(slot)
          write = op != "load" && body.is_a?(Hash) && body["kind"] == "raw" && body["binary"] == true &&
            !writes.include?(slot) && (slot != "" || reads.include?(""))
          next unless read || write
          (read ? reads : writes) << slot
          out << { "accessor" => found[entname], "slot" => slot,
                   "way" => read ? "read" : "write", "match" => call_args(point),
                   "media" => read ? res["media"] : body["media"] }
        end
      end
    end
    out
  end

  # What a call on the point needs: its path parameters, and the fields its
  # selector requires.
  def call_args(point)
    match = {}
    params = point.dig("args", "params")
    (params.is_a?(Array) ? params : []).each do |p|
      match[p["name"]] = "p1" if p.is_a?(Hash) && p["name"].is_a?(String)
    end
    exist = point.dig("select", "exist")
    (exist.is_a?(Array) ? exist : []).each { |key| match[key] = "p1" if key.is_a?(String) }
    match
  end

  # What the other origin answers once the redirect is followed, as the
  # transport hands it on: a 2xx file read as a stream, anything else read
  # whole; a request that gets no answer raises from beneath it.
  FAR = [
    ["ok", ->(url, slot, streamed) {
      head = { "content-location" => url }
      if slot["way"] == "read"
        chunks = [CONTENT.b].each
        chunks.define_singleton_method(:close) { nil }
        { "status" => 200, "statusText" => "OK", "url" => url,
          "headers" => head.merge("content-type" => slot["media"].to_s),
          "json" => -> { nil }, "stream" => streamed ? chunks : nil, "body" => streamed ? nil : CONTENT.b }
      else
        Sweep.response(200, { "id" => "p1" }, head).merge("url" => url)
      end
    }],
    ["denied", ->(url, _slot, _streamed) {
      Sweep.response(403, { "error" => "signature expired", "url" => url },
        { "content-location" => url }).merge("url" => url)
    }],
    ["transport", ->(url, _slot, _streamed) {
      raise SocketError, "getaddrinfo: connection failed (URL was: \\"#{url}\\")"
    }],
  ].freeze

  # The transport's HTTP exchange, scripted for the duration of one transfer:
  # the API redirects every request to the capability URL, and that origin
  # answers as far does. The SDK's own transport and redirect loop run
  # around it.
  def with_transport(far, slot, hops)
    utilities = ${Name}Utilities
    platform = utilities.method(:stream_fetch)
    utilities.define_singleton_method(:stream_fetch) do |uri, _proxy, request, _limits = nil, streamed = true,
                                                         _trust = nil, _signal = nil|
      url = uri.to_s
      hops << url
      if url.start_with?("https://#{CAP_HOST}/")
        [far.call(url, slot, streamed), nil]
      else
        [{ "status" => request.method == "GET" ? 302 : 307, "statusText" => "Found",
           "headers" => { "location" => CAPABILITY }, "json" => -> { nil }, "body" => "" }, nil]
      end
    end
    yield
  ensure
    utilities.singleton_class.send(:remove_method, :stream_fetch)
    utilities.define_singleton_method(:stream_fetch, platform)
  end

  # A live client, as a transfer's redirect is followed only live; the other
  # origin is one a write may follow to when listed.
  def capability_sdk(sinks, listed, cleanopts = nil, extra = [])
    ${Name}TestRunner.extended_client(credential(CANARY["credential"], CANARY["secret"]).merge(
      "base" => "https://api.example.test",
      # Live, a signing scheme is refused without its feature.
      "feature" => diagnostics(sinks).merge(
        "binary" => { "active" => false, "hosts" => listed ? [CAP_HOST] : [] })
        .merge(SIGNS ? { "hmac" => { "active" => true } } : {}),
      "extend" => [CaptureFeature.new(sinks)] + extra,
      "clean" => { "values" => VALUES }.merge(cleanopts || {}),
    ))
  end

  def transfer(sdk, slot, ctrl, sinks)
    held = ctrl["explain"]
    entity = sdk.public_send(slot["accessor"])
    entity.data_set(slot["match"].dup)
    entity.match_set(slot["match"].dup)
    handle = slot["slot"].empty? ? entity.binary : entity.binary(slot["slot"])
    out = nil
    err = nil
    begin
      out = slot["way"] == "read" ? handle.bytes(nil, ctrl) : handle.put(CONTENT.b, nil, ctrl)
    rescue StandardError => e
      err = e
    end
    sinks.concat(Sweep.forms("error", err)) unless err.nil?
    sinks.concat(Sweep.forms("result", out)) unless out.nil?
    sinks.concat(Sweep.forms("match", entity.match_get))
    sinks.concat(Sweep.forms("explain", ctrl["explain"])) unless ctrl["explain"].nil?
    sinks.concat(Sweep.forms("explain:held", held)) unless held.nil? || held.equal?(ctrl["explain"])
    sinks.concat(Sweep.forms("sdk", sdk))
    err
  end

  def test_no_capability_url_leaves_the_sdk_in_any_form
    slots = binary_slots
    if slots.empty?
      Sweep.say "clean: capability skipped, this SDK declares no binary slot",
        "clean: capability swept 0 surface(s), 0 leak(s)"
      skip "no slot of this SDK moves bytes; nothing to sweep"
    end

    sinks = []
    seen = []
    hops = []
    errors = {}
    kept = 0

    slots.each do |slot|
      # A write follows to another origin only where its host is listed.
      (slot["way"] == "write" ? [true, false] : [false]).each do |listed|
        FAR.each do |fname, far|
          VARIANTS.each do |vname, make_ctrl|
            key = "#{slot['way']}/#{slot['slot']}/#{listed ? 'listed' : 'unlisted'}/#{fname}/#{vname}"
            sdk = capability_sdk(sinks, listed, nil, [PlainFeature.new(seen)])
            err = with_transport(far, slot, hops) { transfer(sdk, slot, make_ctrl.call, sinks) }
            errors[key] = err unless err.nil?
            kept += Sweep.kept(sdk)
          end
        end
      end
    end

    leaked = sinks
      .map { |s| [s["name"], Sweep.capability_leaks(s["text"])] }
      .reject { |_, found| found.empty? }

    Sweep.say "clean: capability swept #{sinks.length} surface(s), #{leaked.length} leak(s)"

    assert_equal 0, leaked.length, "a capability URL leaked through: " +
      leaked.map { |name, found| "#{name} [#{found.join(', ')}]" }.uniq.join("; ")

    # The URL is a secret of its call: the client keeps none of it, and the
    # plain words beside its signature stay readable.
    hid = seen.reject { |text| text == PLAIN.join(" ") }
    Sweep.say "clean: capability left #{kept} value(s) with the client, " \\
      "hid plain words in #{hid.length} call(s)"
    assert_equal 0, kept, "a client kept what a capability URL holds after its call"
    refute_empty seen, "no call was asked what it hides"
    assert_empty hid, "a call hides plain words"

    # The positive half: the redirect was followed, and what was refused says so.
    assert hops.include?(CAPABILITY), "no transfer reached the other origin: the sweep followed nothing"
    slots.select { |s| s["way"] == "write" }.each do |slot|
      refused = errors["write/#{slot['slot']}/unlisted/ok/throw"]
      assert_equal "binary_redirect_refused", refused.respond_to?(:code) ? refused.code : refused.inspect,
        "an unlisted write must refuse the redirect"
    end
  end

  def test_the_sweep_can_see_a_capability_url_clean_switched_off_shows_it
    slots = binary_slots
    skip "no slot of this SDK moves bytes; nothing to sweep" if slots.empty?

    sinks = []
    slot = slots.first
    far = FAR.find { |name, _| name == "transport" }[1]
    err = with_transport(far, slot, []) do
      transfer(capability_sdk(sinks, true, { "active" => false }), slot, { "explain" => {} }, sinks)
    end
    refute_nil err, "a transport failure at the other origin must fail the transfer"
    leaked = sinks.select { |s| !Sweep.capability_leaks(s["text"]).empty? }
    assert !leaked.empty?, "with clean off, nothing showed the capability URL: the sweep is blind"
  end
end
`
}


export {
  TestClean
}
