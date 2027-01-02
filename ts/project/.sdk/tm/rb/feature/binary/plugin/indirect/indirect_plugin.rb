# ProjectName SDK binary feature: indirect plugin
#
# Files that move by a link: a URL that an operation's answer states, or that
# the caller holds.
require 'uri'
require_relative '../../../../core/helpers'
require_relative '../../../../core/response'
require_relative '../../../../core/result'
require_relative '../../../../utility/binary'
require_relative '../../../../utility/make_fetch_def'
require_relative '../../../../utility/media'
require_relative '../../../../utility/option'
require_relative '../../../../utility/plain'
require_relative '../../../../utility/prepare_body'
require_relative '../../../../utility/prepare_headers'
require_relative '../../../../utility/transfer'
require_relative '../../binary_session'
require_relative 'link_request'
require_relative 'link_session'

# What a link states, read and shown.
module ProjectNameBinaryIndirect
  S = ProjectNameBinarySession
  R = ProjectNameBinaryLinkRequest
  U = ProjectNameUtilities

  # This near its end, in milliseconds, a link that has been used, or that a
  # record held, is asked for again.
  MARGIN = 60_000
  # Another link would be answered the same: too large, a wrong range, too often.
  STANDING = [413, 416, 429].freeze
  GONE = [401, 403, 410].freeze
  # The methods that move a file, by its direction.
  METHODS = { "read" => %w[GET], "write" => %w[PUT POST PATCH] }.freeze
  FORM_FILE = "file"
  # A URL, or a path from the root of its server: any other text is relative to
  # the path of the answer that it stands in.
  ROOTED = %r{\A\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]}i.freeze
  OCTET_MEDIA = "application/octet-stream"
  HEX = { 64 => "sha-256", 128 => "sha-512" }.freeze
  BASE64 = { 43 => "sha-256", 86 => "sha-512" }.freeze

  # The form that a link takes its file in: the fields it states, then the file.
  # Nil where the link states no field, and names none for the file.
  def self.form_of(stated, named = nil)
    file = named.to_s.empty? ? FORM_FILE : named
    fields = (U.name_map(stated) || {}).reject { |name, value| value.nil? || file == name }
    named.nil? && fields.empty? ? nil : { "fields" => fields, "file" => file }
  end

  # A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
  # Anything else counts as none.
  def self.digest_of(stated)
    text = stated.is_a?(String) ? stated.strip : ""
    field = text[%r{\Asha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):\z}i, 1]
    if field.nil? && text.match?(/\A\h+\z/) && HEX.key?(text.length)
      return { "algorithm" => HEX[text.length], "value" => [[text].pack("H*")].pack("m0") }
    end
    bare = (field || text).sub(/=+\z/, "")
    algorithm = bare.match?(%r{\A[A-Za-z0-9+/]+\z}) ? BASE64[bare.length] : nil
    return nil if algorithm.nil? || (!field.nil? && !text.downcase.start_with?(algorithm))
    { "algorithm" => algorithm, "value" => bare + "=" * ((4 - bare.length % 4) % 4) }
  end

  def self.url_of(ctx, given, base)
    url = R.parsed(given, base)
    return url unless url.nil?
    raise ctx.make_error("binary_link_refused", "The file transfer does not use its link: it is not a URL.")
  end

  # Whether a link the entity's record held can still be used: it states no end,
  # or a time that is not near. A lifetime counts from an answer long past, and an
  # end in a header went with that answer.
  def self.fresh?(link, record)
    expires = link["fact"]["expires"]
    return !link["ends"]["lasting"] && !due?(link) unless link["ends"].nil?
    !expires.to_s.start_with?(S::HEADER) && S.value_at(expires, record, nil).nil?
  end

  def self.due?(link)
    !link["ends"].nil? && link["ends"]["at"] - R.now_ms < MARGIN
  end

  def self.shown(link)
    fact, form = link.values_at("fact", "form")
    out = { "url" => link["url"].to_s }
    out.merge!(fact["session"].nil? ? { "method" => link["method"] } : { "session" => fact["session"] })
    out["headers"] = link["headers"].dup
    out.merge!("fields" => form["fields"].dup, "file" => form["file"]) unless form.nil?
    out["expires"] = R.iso_time(link["ends"]["at"]) unless link["ends"].nil?
    out["complete"] = end_args(link) if "write" == fact["dir"] && !fact["complete"].nil?
    out
  end

  # What the operation that ends a write takes beside the arguments of the match.
  def self.end_args(link)
    action = link["fact"].dig("complete", "action")
    (action.nil? ? {} : { "$action" => action }).merge(link["completes"] || {})
  end

  # A server that honours the first request's key would answer it again, with
  # the link that has just been refused.
  def self.rekey(ctx)
    name = S.key_header(ctx).downcase
    sent = (ctx.spec.headers || {}).keys.find { |key| name == key.to_s.downcase }
    return if sent.nil?
    ctx.spec.headers = ctx.spec.headers.dup
    U.drop_headers(ctx.spec.headers, [name])
    ctx.client.features.find { |feature| "idempotency" == feature.name }&.PreRequest(ctx)
    return unless U.header_value(ctx.spec.headers, name).empty?
    ctx.spec.headers[sent] = ProjectNameHelpers.random_hex(12)
  end

  # The form that a link takes its file in, by the encoder that the SDK's own
  # multipart bodies have.
  def self.encode_form(ctx, form, source, media)
    encode = ctx.utility.codec.is_a?(Hash) ? ctx.utility.codec["multipart"] : nil
    unless encode.respond_to?(:call)
      raise ctx.make_error("body_codec_missing", "This SDK was generated without a multipart encoder.")
    end
    fields = form["fields"].keys.map { |name| { "name" => name } } +
      [{ "name" => form["file"], "binary" => true, "media" => media }]
    at = ctx.dup
    at.point = { "body" => { "kind" => "multipart", "fields" => fields } }
    encoded = encode.call(at, form["fields"], { form["file"] => source })
    raise encoded if encoded.is_a?(ProjectNameError)
    encoded
  end
end

# One call by a link: the operation that hands the link out, and within its
# run the leg, the request at the link's URL, or the requests of the upload
# session that it opens.
class ProjectNameBinaryLinkCall
  I = ProjectNameBinaryIndirect
  R = ProjectNameBinaryLinkRequest
  S = ProjectNameBinarySession
  U = ProjectNameUtilities
  HEARD = ProjectNameControl::HEARD

  def initialize(feature, call, transfer, peek = false)
    @feature = feature
    @call = call
    @transfer = transfer
    @peek = peek
    @link = nil
    # Whether the link is one the entity's record held before the call.
    @held = false
    @links = 0
    @legs = 0
    # What a write was given for an upload session: its options, and the token of
    # one that it takes up again.
    @opts = nil
    @token = nil
  end

  def run(opts = nil, ctrl = nil)
    @call["entity"].is_a?(ProjectNameBinaryLink) ? alone(ctrl) : operate(opts, ctrl)
  end

  def write(source, opts = nil, ctrl = nil)
    @transfer["source"] = source_of(source, S.opt(opts, "digest"), U.binary_opt(ctrl, "signal"))
    @transfer["total"] = @transfer["source"]&.size
    @opts = opts
    begin
      sessions
      run(opts, ctrl)
    ensure
      # A stream that no request came to read is let go all the same. This call and its
      # transfer hold each other until a collection, and the file goes from them now.
      @transfer["source"].release if @transfer["source"].respond_to?(:release)
      @transfer["source"] = nil
    end
  end

  private

  def root
    @call["entity"].get_client.get_root_ctx
  end

  # What a write was handed, checked before a link to it is asked for. Nil
  # where the call is given up on as its stream is read: its run then says so.
  def source_of(given, digest, signal)
    unless digest.nil?
      raise root.make_error("binary_link_refused", "The digest option sends a header, and a file sent " \
        "to a link goes with none but those that the link states.")
    end
    held = given
    if U.stream_body?(given) && !given.is_a?(Hash) && !given.is_a?(Array)
      reading = root.dup
      reading.ctrl = ProjectNameControl.new(signal: signal)
      begin
        held = U.bare_stream(reading, given)
      rescue StandardError
        raise unless ProjectNameControl.cancelled?(signal)
      end
      return nil if ProjectNameControl.cancelled?(signal)
      raise held if held.is_a?(ProjectNameError)
    end
    source = U.as_source(held)
    if source.nil?
      raise root.make_error("binary_source_refused", "put() takes bytes, a String, a stream or a source " \
        "built by client.binary.")
    end
    if source.spent
      raise root.make_error("binary_source_spent", "A stream source is read once, and this one has been: " \
        "build a new one to send it again.")
    end
    source
  end

  # What the upload sessions that this call may open ask of it, checked before
  # any request: a file that none of its links takes is refused at once.
  def sessions
    stated = -> { points.flat_map { |point| facts(point) } }
    unless S.opt(@opts, "resume").nil?
      dialects = stated.call.map { |fact| fact["session"] }.compact
      @token = ProjectNameBinaryLinkSession.resumed(root, S.opt(@opts, "resume"),
        { "entity" => @call["entity"], "slot" => @call["slot"], "dialects" => dialects })
    end
    refusal = nil
    stated.call.each do |fact|
      dialect(fact) unless fact["session"].nil?
      return
    rescue ProjectNameError => e
      refusal ||= e
    end
    raise refusal unless refusal.nil?
  end

  def points
    entity = @call["entity"]
    return [{ "links" => [entity._fact("write")] }] if entity.is_a?(ProjectNameBinaryLink)
    of_entity(@call["op"]).select do |point|
      @call["select"]["$action"].to_s == point.dig("select", "$action").to_s
    end
  end

  def of_entity(op)
    (root.config || {}).dig("entity", @call["entity"].get_name, "op", op, "points") || []
  end

  def dialect(fact)
    ProjectNameBinaryLinkSession.session_dialect(@feature, root, fact, @transfer["source"], size)
  end

  def size
    [S.opt(@opts, "size"), @transfer["source"]&.size, (@token || {})["size"]].find { |n| S.whole?(n) }
  end

  # The run of the link's own operation, which the leg is a part of.
  def operate(opts, ctrl)
    args = S.opt(opts, "args")
    unless args.nil? || args.is_a?(Hash)
      raise root.make_error("request_args_invalid", "The args option is a Hash: the fields that the " \
        "operation which answers the link takes.")
    end
    @transfer.merge!(
      "via" => "link", "filed" => @call["filed"], "held" => !@token.nil? || !asks?,
      "linking" => ->(point) { !facts(point).empty? },
      "before" => ->(ctx) { before(ctx) },
      "answered" => ->(ctx) { answered(ctx) },
      "again" => ->(ctx, headers) { fetch(ctx, asking(headers)) }
    )
    passed = (ctrl || {}).merge("transfer" => @transfer)
    heard = passed[HEARD] ||= {}
    @call["entity"].public_send(@call["op"], (U.text_keys(args) || {}).merge(@call["select"]), passed)
    ended if writes? && !@peek && heard["err"].nil? && complete(ctrl)
  end

  # A session that has done all it was opened for leaves no token.
  def ended
    @feature._drop_session(@link["url"].to_s) unless @link.nil? || @link["fact"]["session"].nil?
  end

  # The operation that tells the API its bytes have arrived, as any other call
  # of it: false where that fails without a raise. The entity takes the answer
  # only where that is its own record.
  def complete(ctrl)
    return true if @link.nil? || @link["fact"]["complete"].nil?
    entity = @call["entity"]
    told = S.copy_of(entity)
    passed = S.inner_ctrl(root, ctrl)
    heard = passed[HEARD] = {}
    told.public_send(@link["fact"]["complete"]["op"], I.end_args(@link), passed)

    field = (root.config || {}).dig("entity", entity.get_name, "id", "field")
    id = S.value_at(field, of(entity, :@_data), nil)
    id = S.value_at(field, of(entity, :@_match), nil) if id.nil?
    if heard["err"].nil? && !id.nil? && id.to_s == S.value_at(field, of(told, :@_data), nil).to_s
      %i[@_data @_match].each { |part| entity.instance_variable_set(part, of(told, part)) }
    end
    heard["err"].nil?
  end

  # What an entity holds, without the hooks that its accessors run.
  def of(entity, part)
    entity.instance_variable_get(part)
  end

  # A link the caller gave: no operation, so no hooks, and held by the
  # client's allow options as direct() is.
  def alone(ctrl)
    link = @call["entity"]
    R.direct_allowed(root)
    @transfer["owner"] = link
    @transfer["again"] = ->(at, headers) { fetch(at, asking(headers)) }
    R.hookless(root, ctrl, @transfer) do |ctx|
      unless @transfer["ifMatch"].nil? && @transfer["ifNoneMatch"].nil?
        raise ctx.make_error("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a " \
          "link, and none is asked for here.")
      end
      take(link._link(ctx, @call["direction"], !@token.nil?))
      move(ctx)
      ended
    end
  end

  def writes?
    "write" == @call["direction"]
  end

  def plain?
    @call["select"]["$action"].nil?
  end

  # Whether asking again changes nothing at the API: an action hands out
  # links, and a plain load reads. A part's operation is asked for each part.
  def asks?
    parts? || !plain? || "load" == @call["op"]
  end

  def parts?
    true == @call["parts"]
  end

  # Another link and its leg stay within the attempts a transfer has.
  def renewable?
    asks? && [@links, @legs].max < U.numeric_option(@feature.options["attempts"], S::ATTEMPTS, 1)
  end

  # The URL of the operation's own request, which a link in its answer may be
  # relative to.
  def asked_at(ctx)
    result = ctx.result
    ctx.result = ProjectNameResult.new({})
    url, err = ctx.utility.make_url.call(ctx)
    ctx.result = result
    return url if err.nil?
    raise ctx.make_error("binary_link_refused", "The file transfer does not use its link: it is relative " \
      "to the URL of an answer, and the entity does not hold what that URL is made of.")
  end

  # Before the operation's request: the entity's record may hold the link, and
  # a token does. Then nothing is asked, and the answer the steps after it read
  # is empty.
  def before(ctx)
    return if (@token.nil? && (parts? || !plain?)) || !ctx.out["request"].nil?
    asks = @token.nil? && asks?
    unless @transfer["ifMatch"].nil? && @transfer["ifNoneMatch"].nil?
      return if asks
      raise ctx.make_error("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a " \
        "link, and this link is one the entity holds already.")
    end
    record = of(ctx.entity, :@_data)
    link = kept_link(ctx, record, ctx.spec.base.to_s)
    # Which answer a record came from is not known: a list's has another URL.
    return if asks && (link.nil? || link["relative"] || !I.fresh?(link, record))
    raise missing(ctx) if link.nil?
    take(link["relative"] ? kept_link(ctx, record, asked_at(ctx)) : link)
    @held = true
    ctx.result = ProjectNameResult.new({})
    ctx.response = ProjectNameResponse.new({ "status" => 200 })
    ctx.out["request"] = ctx.response
  rescue ProjectNameError => e
    ctx.out["request"] = e
  end

  # The link that the call's token stands for, or that the entity's record holds.
  def kept_link(ctx, record, from)
    return read(ctx, record, nil, from) if @token.nil?
    ProjectNameBinaryLinkSession.token_link(@token, facts(ctx.point).first, R.parsed(from))
  end

  def answered(ctx)
    kept = false
    take(given(ctx)) unless @held
    if @peek
      @transfer["stated"] = I.shown(@link)
    else
      move(ctx)
      # The answer to a plain load is the entity's record, and that to a part's
      # operation the part's.
      kept = !@held && (parts? || (plain? && "load" == ctx.op.name))
    end
  ensure
    unless kept
      result = ctx.result
      result.body = result.text = result.resdata = result.resmatch = nil
      ctx.out["result"] = result
    end
  end

  def move(ctx)
    return session(ctx) unless @link["fact"]["session"].nil?
    response = fetch(ctx, asking)
    if writes?
      U.cancel_body(response)
      @feature._stored(@transfer, response)
    else
      # The reader counts the body it reads as an attempt.
      @transfer["attempt"] = @legs - 1
      @transfer["receive"].call(ctx, response)
    end
  ensure
    @transfer["leg"] = false
  end

  # The file goes to an upload session in appends. All of them are this one
  # transfer, and one that fails for good leaves the slot its token.
  def session(ctx)
    fact = @link["fact"]
    way = ProjectNameBinaryLinkWay.new(@feature, ctx, @call, @link, dialect(fact), size, @token)
    state = @token.nil? ? {} : @token.slice("size", "offset", "sha256").merge("resumed" => true)
    @transfer["link"] = fact
    @transfer["leg"] = true
    begin
      @feature.sessions.drive(way, state, @transfer["source"], @transfer, @opts, { "signal" => ctx.ctrl.signal })
    rescue StandardError => e
      ctx.result.status = S.status_of(e)
      expired = e.respond_to?(:code) && "binary_session_expired" == e.code
      ended if expired || !state["refused"].nil?
      raise
    end
    @feature._stored(@transfer, way.last)
    @transfer["info"]["answer"] = way.answer unless way.answer.nil?
  end

  # What a read's leg asks of the file, a resume's own part and validator over
  # the call's.
  def asking(over = nil)
    writes? ? {} : @feature._file_headers(@transfer).merge(over || {})
  end

  # The link in the answer the operation has just had.
  def given(ctx)
    result = ctx.result
    if 300 <= result.status
      raise ctx.make_error("request_status", "request: #{result.status}: #{result.status_text}")
    end
    result.ok = true
    ctx.utility.transform_response.call(ctx)
    result.ok = false
    record = result.resdata.is_a?(Array) ? result.resdata.first : result.resdata
    link = read(ctx, record, result.headers, ctx.out["answerUrl"] || ctx.spec.url)
    raise missing(ctx) if link.nil?
    link
  end

  # The links a point states for this slot, in this direction: to the file,
  # then to an upload session that the SDK knows. A token goes by one of its own
  # kind alone.
  def facts(point)
    stated = ((point || {})["links"] || [])
      .select { |fact| @call["slot"] == fact["slot"] && @call["direction"] == fact["dir"] }
    opened = writes? ? stated.select { |fact| S::PLUGIN.key?(fact["session"]) } : []
    return opened.select { |fact| @token["dialect"] == fact["session"] } unless @token.nil?
    stated.select { |fact| fact["session"].nil? } + opened
  end

  # The first of them that the record holds.
  def read(ctx, record, headers, from)
    stated = ->(path) { S.value_at(path, record, headers) }
    each = ->(paths) { (paths || {}).to_h { |name, path| [name, stated.call(path)] }.compact }
    fact = facts(ctx.point).find { |one| !stated.call(one["url"]).to_s.empty? }
    return nil if fact.nil?
    url = stated.call(fact["url"])
    base = R.parsed(from)
    sent = fact["send"] || {}
    form = writes? && fact["session"].nil? ? I.form_of(stated.call(fact["fields"]), sent["file"]) : nil
    named = fact["headers"].is_a?(String) ? stated.call(fact["headers"]) : each.call(fact["headers"])
    {
      "url" => I.url_of(ctx, url, base),
      # The request that answered it, where there was one.
      "from" => base,
      "relative" => !I::ROOTED.match?(url.to_s),
      "fact" => fact,
      # That of a file's one request. An upload session's have their own.
      "method" => [stated.call(fact["method"]), sent["method"], !writes? ? "GET" : form.nil? ? "PUT" : "POST"]
        .find { |method| !method.to_s.empty? }.to_s.upcase,
      "headers" => R.header_texts(sent["headers"]).merge(R.header_texts(named)),
      "form" => form,
      # What the operation that ends a write takes from the link's answer.
      "completes" => each.call(fact.dig("complete", "fields")),
      "digest" => I.digest_of(stated.call(fact["digest"])),
      "ends" => R.end_of(stated.call(fact["expires"])),
      "used" => false,
    }
  end

  def missing(ctx)
    entity, slot, direction, op, select = @call.values_at("entity", "slot", "direction", "op", "select")
    places = facts(ctx.point).map { |fact| fact["url"] }.join(" or ")
    ctx.make_error("binary_link_missing", "The binary slot \"#{slot}\" of entity \"#{entity.get_name}\" is " \
      "#{'read' == direction ? 'read' : 'written'} by a link, and " \
      "#{asks? ? 'the answer to ' : 'the record that the entity has from '}#{op}" \
      "#{plain? ? '' : " (#{select['$action']})"} holds none at " \
      "#{places.empty? ? 'the place the model names' : places}.")
  end

  def take(link)
    @links += 1
    @link = link
    media = link["fact"]["media"].to_s
    @transfer["media"] = media.empty? ? "*/*" : media
    @transfer["digest"] = link["digest"]
  end

  # Asks the link's operation again, for a link under a key of its own.
  def renew(ctx)
    utility = ctx.utility
    result = ctx.result
    @transfer["leg"] = false
    @transfer["link"] = nil
    I.rekey(ctx)
    ctx.out["request"] = nil
    _, err = utility.make_request.call(ctx)
    # The step that waits on this one holds the call's result.
    renewed = ctx.result
    renewed.instance_variables.each { |part| result.instance_variable_set(part, of(renewed, part)) }
    ctx.result = result
    raise err unless err.nil?
    utility.result_basic.call(ctx)
    utility.result_headers.call(ctx)
    utility.result_body.call(ctx)
    utility.graphql_errors.call(ctx)
    raise R.thrown(result.err) unless result.err.nil?
    @held = false
    take(given(ctx))
  end

  # The answer that carries the file, or takes it, by a new link where one used
  # before is about to end or the far end refuses the one in hand: once each.
  def fetch(ctx, headers)
    renew(ctx) if @link["used"] && I.due?(@link) && renewable?
    renewed = false
    loop do
      response = leg(ctx, headers)
      status = response.status
      return response if 200 == status || 206 == status || (writes? && status.between?(200, 299))
      if !renewed && status.between?(400, 499) && !I::STANDING.include?(status) && renewable? &&
          (!writes? || @transfer["source"].replayable)
        U.cancel_body(response)
        renew(ctx)
        renewed = true
        next
      end
      raise I::GONE.include?(status) ?
        R.failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired") :
        R.failed(ctx, response, "The file could not be #{writes? ? 'written' : 'read'} by its link")
    end
  end

  def leg(ctx, headers)
    link = @link
    method = link["method"]
    moving = I::METHODS[@call["direction"]]
    R.admit(ctx, link, method, moving.include?(method) ? nil : "it is for a #{method}, and a file is " \
      "#{writes? ? 'written' : 'read'} with #{moving.join(' or ')}")

    link["used"] = true
    @legs += 1
    @transfer["link"] = link["fact"]
    @transfer["leg"] = true
    ctx.result.status = -1

    plan = nil
    sent = { "method" => method, "transfer" => @transfer, "headers" => link["headers"].merge(headers) }
    sent["signal"] = ctx.ctrl.signal unless ctx.ctrl.signal.nil?
    begin
      if writes?
        plan = load(ctx, link, sent)
      else
        @transfer["attempt"] = @legs
      end
      fetched, err = @feature._ready(ctx, @transfer, method, -> { R.ask(ctx, link, sent) })
      response = R.answered(ctx, fetched, err)
    rescue StandardError => e
      # A source that failed as it was read says why; the transport names itself.
      raise plan&.failure || e
    ensure
      plan&.release
    end
    @transfer["count"] = @transfer["total"] if writes? && plan.nil?
    R.noted(ctx, link, response)
    response
  end

  # Puts the file into a write's request, as it is or in the link's form.
  # A source read as it is sent goes by a plan, any other from memory.
  def load(ctx, link, sent)
    source = @transfer["source"]
    headers = sent["headers"]
    media = media_of(ctx, link["fact"])
    if link["form"].nil?
      headers["content-type"] = [headers["content-type"], source.type, media, I::OCTET_MEDIA]
        .find { |type| !type.to_s.empty? }
      body = source.is_a?(ProjectNameBinarySource) ? U.to_bytes(source.data) :
        ProjectNameBodyPlan.new([source], headers["content-type"])
    else
      encoded = I.encode_form(ctx, link["form"], source, media)
      headers["content-type"] = encoded["type"]
      body = encoded["body"]
    end
    headers.delete("content-length")
    if body.is_a?(ProjectNameBodyPlan)
      U.plan_body(ctx, body, sent)
      return body
    end
    @transfer["attempt"] += 1
    @transfer["count"] = 0
    sent["body"] = body
    nil
  end

  # The type the model declares for the slot, where it is one and no pattern:
  # that of the operation that writes it directly, else the link's.
  def media_of(_ctx, fact)
    direct = of_entity(@call["filed"]["op"]).find do |point|
      "raw" == point.dig("body", "kind") && @call["slot"] == point.dig("select", "$action").to_s
    end
    [direct&.dig("body", "media"), fact["media"]]
      .find { |media| media.is_a?(String) && !media.empty? && !media.include?("*") }
  end
end

# A file at a URL the caller holds, with a slot handle's methods. There is no
# operation to ask for another link, so its first refusal fails.
class ProjectNameBinaryLink
  I = ProjectNameBinaryIndirect
  R = ProjectNameBinaryLinkRequest
  S = ProjectNameBinarySession
  U = ProjectNameUtilities

  def initialize(ctx, url, opts = nil)
    @ctx = ctx.utility.make_context.call({ "opname" => "direct" }, ctx)
    @url = I.url_of(@ctx, url, base)
    @opts = U.text_keys(opts || {}).dup
    unless @opts["session"].nil? || S::PLUGIN.key?(@opts["session"])
      raise @ctx.make_error("binary_link_refused", "The session option of client.binary.link() names no " \
        "upload session that this SDK knows.")
    end
    # A number of seconds counts from here, not from each call.
    @ends = R.end_of(@opts["expires"])&.fetch("at")
    U.register_capability(@ctx, @url)
  end

  def bytes(opts = nil, ctrl = nil)
    feature.bytes(call_of("read"), opts, ctrl)
  end

  def put(source, opts = nil, ctrl = nil)
    feature.put(call_of("write"), source, opts, ctrl)
  end

  def stream(opts = nil, ctrl = nil)
    feature.stream(call_of("read"), opts, ctrl)
  end

  def open(opts = nil, ctrl = nil)
    stream(opts, ctrl)
  end

  def pipe(sink, opts = nil, ctrl = nil)
    feature.pipe(call_of("read"), sink, opts, ctrl)
  end

  def save(path, opts = nil, ctrl = nil)
    feature.save(call_of("read"), path, opts, ctrl)
  end

  def save_into(dir, opts = nil, ctrl = nil)
    feature.save_into(call_of("read"), dir, opts, ctrl)
  end

  def info
    feature.info(self, "")
  end

  def token
    feature.token(self, "")
  end

  def get_name
    "link"
  end

  def get_client
    @ctx.client
  end

  def match_get
    {}
  end

  def _entctx
    @ctx
  end

  def _url
    @url.to_s
  end

  def _fact(dir)
    { "url" => "", "slot" => "", "dir" => dir, "media" => @opts["type"], "session" => @opts["session"] }.compact
  end

  # The link as a call uses it, one past the end its caller stated refused: an
  # upload that is taken up again goes by the end in its token. The method
  # given is that of a write.
  def _link(ctx, dir, resumes)
    session = @opts["session"]
    if !session.nil? && "read" == dir
      raise ctx.make_error("binary_link_refused", "The file transfer does not use its link: it opens an " \
        "upload session, which is written and never read.")
    end
    if !resumes && !@ends.nil? && @ends <= R.now_ms
      raise ctx.make_error("binary_link_expired", "The link to the file ended at #{R.iso_time(@ends)}.")
    end
    {
      "url" => @url,
      "from" => base,
      "fact" => _fact(dir),
      "method" => "read" == dir ? "GET" : (@opts["method"].to_s.empty? ? "PUT" : @opts["method"].to_s).upcase,
      "headers" => R.header_texts(@opts["headers"]),
      "digest" => I.digest_of(@opts["digest"]),
      "ends" => session.nil? || @ends.nil? ? nil : { "at" => @ends },
      "used" => false,
    }
  end

  # Never the URL, which is a secret.
  def to_h
    { "binary$" => "link" }
  end

  def as_json(*)
    to_h
  end

  def to_json(*args)
    to_h.to_json(*args)
  end

  def to_s
    "BinaryLink"
  end
  alias inspect to_s

  private

  def base
    R.parsed(U.option(@ctx, U::OPTION["base"]).to_s)
  end

  def feature
    @ctx.client._binary
  end

  def call_of(direction)
    { "entity" => self, "slot" => "", "op" => "direct", "select" => {}, "direction" => direction, "filed" => {} }
  end
end

ProjectNameBinaryIndirectPlugin = {
  "name" => "indirect",
  "source" => ->(ctx, url, opts = nil) { ProjectNameBinaryLink.new(ctx, url, opts) },
  "read" => lambda do |feature, call, opts, ctrl, transfer|
    ProjectNameBinaryLinkCall.new(feature, call, transfer).run(opts, ctrl)
  end,
  "write" => lambda do |feature, call, source, opts, ctrl, transfer|
    ProjectNameBinaryLinkCall.new(feature, call, transfer).write(source, opts, ctrl)
  end,
  # The link as data; no byte moves.
  "show" => lambda do |feature, call, opts, ctrl, transfer|
    ProjectNameBinaryLinkCall.new(feature, call, transfer, true).run(opts, ctrl)
  end,
  "abort" => ->(root, token, ctrl = nil) { ProjectNameBinaryLinkSession.abandon(root, token, ctrl) },
}.freeze
