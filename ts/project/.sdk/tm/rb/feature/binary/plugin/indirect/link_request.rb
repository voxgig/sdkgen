# ProjectName SDK binary feature: a request at a link's URL
#
# What the indirect plugin's calls and its upload sessions share: when a link
# ends, what must hold before its URL is asked, and what its answers say.
require 'date'
require 'uri'
require_relative '../../../../core/response'
require_relative '../../../../core/result'
require_relative '../../../../core/spec'
require_relative '../../../../utility/media'
require_relative '../../../../utility/option'
require_relative '../../../../utility/origin'
require_relative '../../../../utility/plain'
require_relative '../../../../utility/prepare_headers'
require_relative '../../../../utility/result_body'
require_relative '../../../../utility/transfer'
require_relative '../../binary_session'

module ProjectNameBinaryLinkRequest
  U = ProjectNameUtilities

  # A number this large is a time, in milliseconds or seconds: a smaller one is
  # how long the link lasts.
  EPOCH_MS = 1_000_000_000_000
  EPOCH_S = 1_000_000_000
  # The last time that a date holds in every target, in milliseconds.
  TIME_MAX = 8_640_000_000_000_000

  ISO_TIME = /\A(\d{4}-\d\d-\d\d)(?:[T ](\d\d:\d\d)(:\d\d)?(\.\d+)?)? ?(Z|[+-]\d\d:?\d\d)?\z/i.freeze
  NAMED_TIME = /\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b.*\b\d{4}\b/i.freeze

  # What Ruby refuses a whole URL for. Each goes percent-encoded, as a browser
  # sends most of them; a bracket stands in a host and in a query as it is.
  LOOSE = /[^!#-;=?-\[\]_a-z~]|%(?!\h\h)/n.freeze
  URL_PARTS = %r{\A((?:[a-z][a-z0-9+.-]*:)?(?:[/\\]{2}[^/\\?#]*)?)([^?#]*)(.*)\z}mni.freeze

  PREFIX = "ProjectNameSDK: direct: "

  def self.now_ms
    (Time.now.to_f * 1000).to_i
  end

  def self.iso_time(at)
    Time.at(at / 1000r).utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ")
  end

  def self.header_texts(given)
    (U.name_map(given) || {}).each_with_object({}) do |(name, value), out|
      out[name.to_s.downcase] = U.wire_text(value) unless value.nil?
    end
  end

  # Nil for what is no URL, so for a relative one without a base.
  def self.parsed(url, base = nil)
    encoded = ->(part, bytes) { part.gsub(bytes) { |found| format("%%%02X", found.ord) } }
    text = url.to_s.b.gsub(/\A[\x00-\x20]+|[\x00-\x20]+\z/n, "").delete("\t\r\n")
    origin, path, rest = text.match(URL_PARTS).captures
    text = origin.tr("\\", "/") + encoded.call(encoded.call(path.tr("\\", "/"), LOOSE), /[\[\]]/n) +
      encoded.call(rest, LOOSE)
    uri = base.nil? ? URI.parse(text) : ProjectNameUtilities.joined(base, text)
    return nil if uri.scheme.nil?
    return uri unless uri.is_a?(URI::HTTP)
    return nil if uri.host.to_s.empty? || 65535 < uri.port
    uri.normalize
  rescue URI::Error
    nil
  end

  # When a link ends: at a time, one without an offset taken as UTC, or after
  # a number of seconds from now. Nil where the text is neither, or is a time
  # that no date holds.
  def self.end_of(stated)
    text = (stated.is_a?(Numeric) ? U.scalar_text(stated) : stated).to_s.strip
    count = text.match?(/\A\d+(\.\d+)?\z/) ? text.to_r : nil
    return { "at" => now_ms + (1000 * count).to_i, "lasting" => true } if !count.nil? && count < EPOCH_S
    at = count.nil? ? time_of(text) : (EPOCH_MS <= count ? count : 1000 * count).to_i
    at.nil? || TIME_MAX < at.abs ? nil : { "at" => at, "lasting" => false }
  end

  # A time in ISO 8601, or in a header's form with a month by its name.
  def self.time_of(text)
    iso = ISO_TIME.match(text)
    return nil if iso.nil? && !text.match?(NAMED_TIME)
    unless iso.nil?
      date, clock, seconds, part, offset = iso.captures
      text = "#{date}T#{clock || '00:00'}#{seconds || ':00'}#{part}#{offset || 'Z'}"
    end
    (DateTime.parse(text).to_time.to_r * 1000).to_i
  rescue ArgumentError
    nil
  end

  # What must hold before a request goes to a link's URL. `unfit` is what the
  # call itself has against the link.
  def self.admit(ctx, link, method, unfit = nil)
    url = link["url"]
    U.register_capability(ctx, url)
    U.register_stated(ctx, link["headers"])
    U.register_stated(ctx, link.dig("form", "fields"))

    why = U.link_refusal(ctx, link["from"], url) || unfit
    unless why.nil?
      raise ctx.make_error("binary_link_refused", "The file transfer does not use its link: #{why}.")
    end
    allowed = U.option(ctx, U::DERIVED["allowmethod"])
    # A HEAD asks for less than the GET does.
    unless U.allows(allowed, method) || ("HEAD" == method && U.allows(allowed, "GET"))
      allow_method = U::OPTION["allow.method"]
      raise ctx.make_error("spec_method_allow", "Method \"#{method}\" not allowed by SDK option " \
        "#{allow_method["path"]} value: \"#{U.listed(U.option(ctx, allow_method))}\"")
    end

    U.binary_cancelled!(ctx)
  end

  # Sends the request as direct() would to one of the API's origins, and bare to
  # any other.
  def self.ask(ctx, link, given)
    url = link["url"].to_s
    U.api_origin?(ctx, url, link["fact"]) ? own(ctx, link["url"], given) : U.bare_request(ctx, url, given)
  end

  # The secrets feature places a credential at the transport, so nothing is
  # resolved for it here.
  def self.own(ctx, url, given)
    utility = ctx.utility
    transfer = given["transfer"]
    path = url.path + (url.query.nil? ? "" : "?#{url.query}")
    made = utility.make_context.call({
      "opname" => "direct", "ctrl" => { "headers" => ctx.ctrl.headers, "signal" => ctx.ctrl.signal },
    }, ctx.client.get_root_ctx)
    made.out["direct"] = { "path" => path, "headers" => given["headers"] }
    sent = utility.prepare_headers.call(made)
    U.drop_headers(sent, [ProjectNameBinarySession.key_header(ctx).downcase])
    if "read" == transfer["direction"] && U.header_value(sent, "accept").empty?
      sent["accept"] = transfer["media"]
    end
    made.spec = ProjectNameSpec.new({
      "base" => U.origin_of(url.to_s), "path" => path, "followed" => true, "method" => given["method"],
      "headers" => sent, "step" => "start",
    })
    _, err = utility.prepare_auth.call(made)
    raise err unless err.nil?
    fetchdef, err = utility.make_fetch_def.call(made)
    raise err unless err.nil?
    headers = fetchdef["headers"].dup
    U.drop_headers(headers, given["headers"].keys)
    transfer["names"] = U.own_names(made)
    utility.fetcher.call(ctx, fetchdef["url"],
      fetchdef.merge(given).merge("headers" => headers.merge(given["headers"])))
  end

  # A transport may say what failed as text alone.
  def self.thrown(err)
    err.is_a?(Exception) ? err : RuntimeError.new(err.to_s)
  end

  # A transport's answer, or what it failed with raised. The transport runs to
  # its end, so a call cancelled meanwhile is cancelled whatever it answered.
  def self.answered(ctx, fetched, err)
    if U.binary_cancelled?(ctx) || !err.nil?
      U.cancel_body(fetched)
      U.binary_cancelled!(ctx)
      raise thrown(err)
    end
    raise ctx.make_error("request_no_response", "response: undefined") if fetched.nil?
    raise ctx.make_error("request_invalid_response", "response: invalid type") unless fetched.is_a?(Hash)
    ProjectNameResponse.new(fetched)
  end

  # The call's result takes an answer without its body, which is the far end's.
  def self.noted(ctx, link, response)
    U.register_location(ctx, link["url"].to_s, { "headers" => response.headers })
    ctx.result.status = response.status
    ctx.result.status_text = response.status_text
    ctx.response = ProjectNameResponse.new({
      "status" => response.status, "statusText" => response.status_text, "headers" => response.headers,
    })
  end

  # The error for a far end's refusal, with its status and the start of its text.
  def self.failed(ctx, response, what, code = "binary_link_failed")
    err = ctx.make_error(code, "#{what} (#{U.answer_detail(ctx, response)}).")
    err.status = response.status
    err
  end

  def self.direct_allowed(root)
    raise root.client.op_denied("direct")["err"] unless root.client.op_allowed?("direct")
  end

  # Runs a call that is no operation, so that has no hooks, and gives its
  # failure as direct() does.
  def self.hookless(root, ctrl, transfer)
    ctx = root.utility.make_context.call({
      "opname" => "direct", "ctrl" => (ctrl || {}).merge("transfer" => transfer),
    }, root)
    ctx.result = ProjectNameResult.new({})
    transfer["via"] = "link"
    begin
      yield ctx
      ctx.result.ok = true
    rescue StandardError => e
      err = e.is_a?(ProjectNameError) ? e : ProjectNameError.new(e.to_s, ctx: ctx)
      err.msg = PREFIX + err.msg.to_s unless err.msg.to_s.start_with?(PREFIX)
      err.status = ctx.result.status
      err = ctx.utility.clean.call(ctx, err)
      ctx.ctrl.err = err
      raise err, cause: nil unless false == ctx.ctrl.throw_err
    end
  end
end
