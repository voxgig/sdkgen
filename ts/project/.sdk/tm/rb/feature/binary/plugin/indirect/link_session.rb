# ProjectName SDK binary feature: an upload session at a link
#
# A session reached at the URL that an answer hands out, the token that takes
# one up again, and the request that ends one.
require 'json'
require 'uri'
require_relative '../../../../utility/binary'
require_relative '../../../../utility/make_fetch_def'
require_relative '../../../../utility/media'
require_relative '../../../../utility/op_key'
require_relative '../../../../utility/option'
require_relative '../../../../utility/plain'
require_relative '../../../../utility/result_body'
require_relative '../../../../utility/transfer'
require_relative '../../binary_session'
require_relative 'link_request'

module ProjectNameBinaryLinkSession
  S = ProjectNameBinarySession
  R = ProjectNameBinaryLinkRequest
  U = ProjectNameUtilities

  OCTET_MEDIA = "application/octet-stream"
  # The most that is read of the JSON in a far end's answer.
  ANSWER_MAX = 65536
  # What a session that is no more answers a request to end it. A 499 is the
  # answer of one that has just been cancelled.
  ENDED = [404, 410, 499].freeze

  def self.invalid(ctx, why)
    ctx.make_error("binary_resume_invalid", "The resume token does not fit this upload: #{why}.")
  end

  # How the upload session that an entity is ends, by the operation that its API has for it.
  def self.ending(ctx, token)
    session = (ctx.config || {}).dig("entity", S.opt(token, "entity").to_s, "session") || {}
    return "call its remove() to end it" unless S::PARTS == session["dialect"]
    op, action = (session["abort"] || {}).values_at("op", "action")
    return "its API has no operation that gives it up" if op.nil?
    "call its #{op}(#{action.nil? ? '' : "{ \"$action\" => \"#{action}\" }"}) to give it up"
  end

  # A slot's own session token; `rather` is what to do with an entity's.
  def self.slot_token(ctx, given, rather)
    token = given.is_a?(Hash) ? given.transform_keys(&:to_s) : {}
    raise invalid(ctx, "it is not an upload session's") unless S::TOKEN == token["binary$"]
    unless token["slot"].is_a?(String)
      raise invalid(ctx, "it is of an entity that is itself a session: #{rather}")
    end
    token
  end

  def self.token_url(ctx, token)
    url = token["url"].is_a?(String) ? R.parsed(token["url"]) : nil
    raise invalid(ctx, "its URL is not one of http or https") unless url.is_a?(URI::HTTP)
    unless url.user.to_s.empty? && url.password.to_s.empty?
      raise invalid(ctx, "its URL holds a user name or a password")
    end
    url
  end

  # A token the caller kept, checked against the call that would use it.
  def self.resumed(ctx, given, call)
    token = slot_token(ctx, given, "give it to that entity's resume()")
    entity, slot, dialects = call.values_at("entity", "slot", "dialects")
    if entity.get_name != token["entity"] || slot != token["slot"]
      raise invalid(ctx, "it is for another entity or slot")
    end
    unless dialects.include?(token["dialect"])
      raise invalid(ctx, dialects.empty? ? "what it is given to is not written in an upload session" :
        "it is for another kind of upload session")
    end
    raise invalid(ctx, "it is for another record") unless U.same_match?(ctx, token["match"], entity.match_get)
    unless S.whole?(token["offset"]) && S.whole?(token["size"]) && token["offset"] <= token["size"]
      raise invalid(ctx, "it holds no whole offset within a whole size")
    end
    sha = token["sha256"]
    unless sha.nil? || (sha.is_a?(String) && sha.match?(S::DIGEST))
      raise invalid(ctx, "it holds a digest that is no SHA-256")
    end
    url = token_url(ctx, token).to_s
    at = ProjectNameBinaryFeature.url_of(entity)
    raise invalid(ctx, "it is of a session at another link") unless at.nil? || url == at
    ends = R.end_of(token["expires"])
    if !ends.nil? && ends["at"] <= R.now_ms
      ctx.client._binary._drop_session(url)
      raise ctx.make_error("binary_session_expired", "The upload session ended at " \
        "#{R.iso_time(ends['at'])}: open a new one.")
    end
    token.merge("url" => url)
  end

  # The link that a token stands for, with the headers that the model states:
  # what an answer stated is no part of a token.
  def self.token_link(token, fact, from)
    {
      "url" => URI.parse(token["url"]), "from" => from, "fact" => fact, "used" => false,
      "headers" => R.header_texts(fact.dig("send", "headers")),
      "completes" => token["completes"].is_a?(Hash) ? U.text_keys(token["completes"]).dup : nil,
    }
  end

  # What an upload session's dialect puts on the wire at a URL, by its plugin.
  # It is asked for before any request, so that a file which it cannot take opens
  # no session. The source is nil where the call was given up on.
  def self.session_dialect(feature, ctx, fact, source, size)
    link = feature._plugin(ctx, S::PLUGIN[fact["session"]], "This upload session")["link"]
    return link if source.nil?
    why = if !source.respond_to?(:open_at)
            "put() sends bytes, a String or a source built by client.binary to an upload session."
          elsif size.nil? && true == link["sized"]
            "put() needs the size of what it sends to this upload session: give a source that knows it, " \
              "or the size option."
          elsif 0 == size && false == link["empty"]
            "This upload session takes no empty file."
          end
    raise ctx.make_error("binary_source_refused", why) unless why.nil?
    link
  end

  # One request at a session's URL, with a transfer record of its own: the call's
  # is the whole upload's, and `retry` reads here which request is an append.
  def self.request(ctx, link, asked, source = nil, size = nil)
    R.admit(ctx, link, asked["method"])
    append = !source.nil?
    transfer = {
      "slot" => (ctx.transfer || {})["slot"] || "", "direction" => "write", "via" => "link",
      "link" => link["fact"], "leg" => true, "append" => append, "size" => size, "count" => 0, "attempt" => 0,
    }
    headers = (append ? { "content-type" => OCTET_MEDIA } : {}).merge(link["headers"])
    headers.delete("content-length")
    given = { "method" => asked["method"], "transfer" => transfer, "headers" => headers.merge(asked["headers"]) }
    given["signal"] = ctx.ctrl.signal unless ctx.ctrl.signal.nil?

    plan = nil
    begin
      if append
        plan = ProjectNameBodyPlan.new([source], given["headers"]["content-type"])
        sending = ctx.dup
        sending.transfer = transfer
        U.plan_body(sending, plan, given)
      end
      fetched, err = R.ask(ctx, link, given)
      response = R.answered(ctx, fetched, err)
    rescue StandardError => e
      raise plan&.failure || e
    ensure
      plan&.release
    end
    R.noted(ctx, link, response)
    response
  end

  # The JSON of an answer as data, or nil where it holds none, or more than is
  # read of one.
  def self.json_of(response)
    type = U.header_value(response.headers, "content-type")
    return nil unless type.empty? || U.json_media?(type)
    return response.json_func&.call if response.json_only && response.stream.nil?
    JSON.parse(U.json_text(U::BoundedText.call(response, ANSWER_MAX)))
  rescue JSON::ParserError, EncodingError
    nil
  end

  # The link that a token's session was handed out by, and the point that states
  # it. A session has no operation of its own to end it: one that hands it out
  # says whether it may be.
  def self.handed_by(ctx, token)
    ops = (ctx.config || {}).dig("entity", token["entity"], "op") || {}
    ways = ops.flat_map do |op, made|
      (made["points"] || []).flat_map do |point|
        action = point.dig("select", "$action").to_s
        (point["links"] || [])
          .select { |fact| "write" == fact["dir"] && token.values_at("slot", "dialect") == fact.values_at("slot", "session") }
          .map { |fact| { "op" => op, "action" => action.empty? ? nil : action, "fact" => fact, "point" => point } }
      end
    end
    if ways.empty?
      unless "link" == token["entity"] && "" == token["slot"] && S::PLUGIN.key?(token["dialect"])
        raise invalid(ctx, "it is of no slot that this SDK writes in an upload session")
      end
      R.direct_allowed(ctx)
      return { "fact" => { "url" => "", "slot" => "", "dir" => "write", "session" => token["dialect"] } }
    end
    allowed = U.option(ctx, U::DERIVED["allowop"])
    called = ctx.dup
    called.op = ProjectNameOperation.new({ "entity" => token["entity"] })
    held = ways.find { |way| U.op_keys(called, way).any? { |key| U.allows(allowed, key) } }
    return held unless held.nil?
    allow_op = U::OPTION["allow.op"]
    raise ctx.make_error("point_op_allow", "Operation \"#{ways[0].values_at('op', 'action').compact.join(':')}\" " \
      "not allowed by SDK option #{allow_op["path"]} value: \"#{U.listed(U.option(ctx, allow_op))}\"")
  end

  # Ends an upload session at its URL, by a request of no operation.
  def self.abandon(root, given, ctrl = nil)
    feature = root.client._binary
    transfer = { "slot" => "", "direction" => "write", "count" => 0 }
    R.hookless(root, ctrl, transfer) do |ctx|
      raise feature._denied(ctx, "write") if false == feature.options["write"]
      token = slot_token(ctx, given, ending(ctx, given))
      held = handed_by(ctx, token)
      ctx.point = held["point"]
      base = R.parsed(U.option(ctx, U::OPTION["base"]).to_s)
      link = token_link(token.merge("url" => token_url(ctx, token).to_s), held["fact"], base)
      dialect = session_dialect(feature, ctx, held["fact"], nil, nil)
      response = request(ctx, link, dialect["abandon"].call)
      unless response.status.between?(200, 299) || ENDED.include?(response.status)
        raise R.failed(ctx, response, "The upload session could not be ended")
      end
      U.cancel_body(response)
      feature._drop_session(link["url"].to_s)
    end
    nil
  end
end

# A session reached at the URL that an answer hands out. The dialect's plugin
# says what each request is and reads what it is answered.
class ProjectNameBinaryLinkWay < ProjectNameBinarySessionWay
  L = ProjectNameBinaryLinkSession
  R = ProjectNameBinaryLinkRequest
  S = ProjectNameBinarySession
  U = ProjectNameUtilities

  # The answer by which the upload is complete, and the JSON that it held.
  attr_reader :last, :answer

  def initialize(feature, ctx, call, link, dialect, size, token = nil)
    super()
    @feature = feature
    @ctx = ctx
    @call_name = "put()"
    @signals = dialect["signals"]
    @call = call
    @link = link
    @dialect = dialect
    @match = token.nil? ? call["entity"].match_get : token["match"]
    @size = size
    # Whether this call opened the session, and has not asked it a thing yet.
    @opened = token.nil?
    @ends = (token.nil? ? link["ends"] : R.end_of(token["expires"]))&.fetch("at")
    @registered = false
  end

  def grain
    @dialect["grain"] || super
  end

  def most
    @dialect["most"]
  end

  def empty
    false != @dialect["empty"]
  end

  def offset
    said = ask("offset", @dialect["offset"].call(@size))
    raise said["err"] unless said["err"].nil?
    offset, size, complete = said["told"].values_at("offset", "size", "complete")
    raise S.unfit(@ctx) if offset.nil? || U::UNFIT == offset || U::UNFIT == size
    begun(offset, size || @size, complete) if @opened && 0 < offset
    @opened = false
    @size ||= size
    { "offset" => offset, "size" => size, "limit" => said["told"]["limit"], "complete" => complete }
  end

  def append(cursor, offset, length, final)
    said = ask("append", @dialect["append"].call(offset, length, @size, final), cursor.slice(offset, length))
    told = said["told"]
    # An answer that does not say how far it got is as good as lost.
    return { "err" => S.unfit(@ctx) } if said["err"].nil? && U::UNFIT == told["offset"]
    { "offset" => told["offset"], "complete" => told["complete"], "err" => said["err"], "after" => said["after"] }
  end

  # The slot's token from now on. It outlives the call, so its URL is masked
  # for as long as the client lives.
  def keep(state, begun = false)
    url = @link["url"]
    unless @registered
      @registered = true
      add = @ctx.utility.clean_add
      U.capability_forms(@ctx, url).each { |form| add.call(@ctx, form) } if add.respond_to?(:call)
    end
    entity = @call["entity"]
    completes = @link["completes"] || {}
    @feature._keep_session(entity, @call["slot"], {
      "binary$" => S::TOKEN, "entity" => entity.get_name, "slot" => @call["slot"],
      "dialect" => @link["fact"]["session"], "match" => @match, "url" => url.to_s,
      "size" => state["size"], "offset" => state["offset"], "sha256" => state["sha256"],
      "expires" => @ends.nil? ? nil : R.iso_time(@ends), "completes" => completes.empty? ? nil : completes,
    }.compact, begun)
  end

  private

  # A session that the API hands out with bytes in it. Nothing shows whose they
  # are, so this file follows them only where the caller resumes it.
  def begun(offset, size, complete)
    if true == complete || (!size.nil? && size <= offset)
      raise S.conflict(@ctx, "held a whole file before this call sent any of its own: ask the API for " \
        "another session")
    end
    # No token goes without a size, and neither does the upload.
    return if size.nil?
    keep({ "size" => size, "offset" => offset }, true)
    raise S.conflict(@ctx, "held #{offset} bytes before this call sent any: give token() as the resume " \
      "option to go on from there, or end it with client.binary.abort() and ask the API for another")
  end

  # What an answer says of the session, with its refusal as `err`. A refusal of
  # the SDK's own ends the upload.
  def ask(phase, asked, source = nil)
    response = begin
      L.request(@ctx, @link, asked, source, @size)
    rescue StandardError => e
      raise if e.respond_to?(:code) && S::REFUSAL.match?(e.code.to_s)
      return { "told" => {}, "err" => e }
    end

    status = response.status
    headers = S.header_map(response.headers)
    taken = status.between?(200, 299) || (@dialect["partial"] || []).include?(status)
    record = taken && @dialect["bodied"] ? L.json_of(response) : nil
    told = @dialect["told"].call({
      "phase" => phase, "status" => status, "headers" => headers, "record" => record, "size" => @size,
    })
    unless taken
      err = R.failed(@ctx, response, "The file could not be written in its upload session")
      return { "told" => told, "err" => err, "after" => headers["retry-after"] }
    end
    if told["complete"].nil? ? !told["offset"].nil? && told["offset"] == @size : told["complete"]
      @last = response
      @answer = @dialect["bodied"] ? record : L.json_of(response)
    end
    U.cancel_body(response)
    @ends = R.end_of(told["expires"])&.fetch("at") || @ends
    { "told" => told }
  end
end
