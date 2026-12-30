# ProjectName SDK hmac feature

require 'base64'
require 'openssl'
require 'securerandom'
require 'uri'

require_relative 'base_feature'
require_relative '../utility/struct/voxgig_struct'
require_relative '../utility/media'
require_relative '../utility/binary'
require_relative '../utility/clean'
require_relative '../utility/option'
require_relative '../utility/origin'

# Each attempt that reaches the base transport is signed afresh, with a new
# nonce and timestamp, so a retry is never a replay; a response that never
# reaches the transport is never signed.
class ProjectNameHmacFeature < ProjectNameBaseFeature
  def initialize
    super
    @version = "0.0.1"
    @name = "hmac"
    @active = false
    @client = nil
    @options = {}
    @format = nil
    @lock = Mutex.new
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true

    return unless @active

    if @client.instance_variable_get(:@_hmac).nil?
      @client.instance_variable_set(:@_hmac, { "signed" => 0, "refused" => 0 })
    end

    @format = ProjectNameHmacFeature.signing_format(ctx)
    return if @format.nil?

    # The signature's header is masked by its name, as a credential header is.
    header = @format["header"]
    if ctx.cleancfg.is_a?(Hash) && !ctx.utility.clean_secret.call(ctx, header, "")
      ctx.cleancfg["keys"] << ProjectNameUtilities::CleanSupport.normkey(header)
    end

    feature = self
    utility = ctx.utility
    inner = utility.fetcher

    utility.fetcher = ->(fctx, fullurl, fetchdef) {
      signed, err = feature.sign(fctx, fullurl, fetchdef)
      return nil, err unless err.nil?
      inner.call(fctx, fullurl, signed)
    }

    # The base transport asks it to sign each redirect hop it follows itself.
    @client.instance_variable_set(:@_signer, ->(sctx, url, fetchdef) { feature.sign(sctx, url, fetchdef) })
  end

  def sign(ctx, url, fetchdef)
    return fetchdef, nil unless ProjectNameUtilities.bare_of(ctx, url, fetchdef).nil?
    fmt = @format
    testmode = ProjectNameUtilities.option(ctx, ProjectNameUtilities::DERIVED["testmode"]) == true
    scheme = ProjectNameHmacFeature.signing_scheme(ctx)
    # Each read as the secrets feature resolved it, where it is on.
    secret = ProjectNameUtilities.held_option(ctx, ProjectNameUtilities.slot_id(scheme, "secret"))
    ident = ProjectNameUtilities.held_option(ctx, ProjectNameUtilities.slot_id(scheme, "id"))
    unless filled?(ident) && filled?(secret)
      return fetchdef, nil if testmode
      return nil, refuse(ctx, "hmac_credential",
        "the hmac scheme signs with the #{ProjectNameHmacFeature.slot_path(scheme, "id")} and " \
        "#{ProjectNameHmacFeature.slot_path(scheme, "secret")} options, and " +
        ProjectNameHmacFeature.slot_path(scheme, filled?(ident) ? "secret" : "id") + " is not set")
    end

    key = ProjectNameHmacFeature.key_bytes(secret, fmt["decode"])
    if key.nil?
      return nil, refuse(ctx, "hmac_secret",
        "the #{ProjectNameHmacFeature.slot_path(scheme, "secret")} option is not " + fmt["decode"])
    end

    hashed = fmt["sign"].include?("bodyhash") || fmt["value"].include?("bodyhash")
    body = hashed ? body_bytes(ctx, fetchdef) : "".b
    if body.is_a?(Symbol)
      return nil, refuse(ctx, "hmac_body",
        "the hmac scheme hashes the body it signs, and a #{body} body cannot be " \
        "hashed without buffering it")
    end

    if fmt["sign"].include?("contenttype") || fmt["value"].include?("contenttype")
      fetchdef = ProjectNameHmacFeature.with_body_type(fetchdef)
    end

    seam = testmode ? { "now" => ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["system.now"]),
                        "nonce" => ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["system.nonce"]) } : {}
    # Without a base, as in a test, the URL is a path alone.
    at = URI.parse(url.to_s)
    query = at.query.to_s
    nonce = seam["nonce"]
    unless nonce.is_a?(String)
      nonce = ProjectNameHmacFeature.encode(
        SecureRandom.random_bytes(fmt["nonce"]["bytes"]), fmt["nonce"]["output"])
    end
    now = seam["now"]
    ms = now.is_a?(Numeric) ? now * 1000 : (Time.now.to_r * 1000)
    host = at.host.nil? ? "" : (at.port.nil? || at.port == at.default_port ? at.host : "#{at.host}:#{at.port}")
    headers = fetchdef["headers"]
    values = {
      "method" => (fetchdef["method"] || "GET").to_s.upcase,
      "path" => at.path.to_s + ("path+query" == fmt["path"] && !query.empty? ? "?" + query : ""),
      "query" => query,
      "host" => host,
      "contenttype" => ProjectNameUtilities.header_value(headers, "content-type"),
      "nonce" => nonce,
      "timestamp" => ProjectNameHmacFeature.stamp(ms, fmt["time"]),
      "bodyhash" => hashed ? ProjectNameHmacFeature.encode(
        ProjectNameHmacFeature.digest(fmt["body"]["digest"], body), fmt["body"]["output"]) : "",
      "id" => ident.to_s,
    }
    values["signature"] = ProjectNameHmacFeature.encode(
      ProjectNameHmacFeature.hmac(fmt["digest"], key, ProjectNameHmacFeature.fill(fmt["sign"], values)),
      fmt["output"])

    track("signed")
    [fetchdef.merge("headers" => ProjectNameHmacFeature.with_header(
      headers, fmt["header"], ProjectNameHmacFeature.fill(fmt["value"], values))), nil]
  end

  def refuse(ctx, code, why)
    track("refused")
    ctx.make_error(code, why)
  end

  def track(outcome)
    @lock.synchronize { @client.instance_variable_get(:@_hmac)[outcome] += 1 }
  end

  def filled?(value)
    value.is_a?(String) && !value.empty?
  end

  # The bytes the transport sends, or the kind of a body it would have to buffer.
  def body_bytes(ctx, fetchdef)
    body = fetchdef["body"]
    specbody = ctx.spec.respond_to?(:body) ? ctx.spec.body : nil
    return :stream if ProjectNameUtilities.stream_body?(body) || ProjectNameUtilities.stream?(specbody)
    if "multipart" == ProjectNameStruct.getpath(ctx.point, "body.kind") ||
       ProjectNameUtilities.header_value(fetchdef["headers"], "content-type").match?(/\Amultipart\//i)
      return :multipart
    end
    return "".b if body.nil?
    body.is_a?(String) ? body.b : body.to_s.encode(Encoding::UTF_8).b
  end

  # The scheme of the client's set that signs, and its format; nil where the
  # client authenticates some other way.
  def self.signing_scheme(ctx)
    schemes = ProjectNameStruct.getprop(ProjectNameUtilities.auth_set(ctx), "scheme")
    (schemes.is_a?(Array) ? schemes : []).find { |s| s.is_a?(Hash) && "hmac" == s["kind"] }
  end

  def self.signing_format(ctx)
    scheme = signing_scheme(ctx)
    scheme.nil? ? nil : scheme["hmac"]
  end

  # Where a caller sets the option a slot of the scheme reads.
  def self.slot_path(scheme, slot)
    id = ProjectNameUtilities.slot_id(scheme, slot) || slot
    entry = ProjectNameUtilities::OPTION[id]
    entry.nil? ? id : entry["path"]
  end

  def self.key_bytes(secret, decode)
    case decode
    when "hex"
      secret.match?(/\A(?:[0-9a-fA-F]{2})+\z/) ? [secret].pack("H*") : nil
    when "base64"
      begin
        Base64.strict_decode64(secret)
      rescue ArgumentError
        nil
      end
    else
      secret.dup.force_encoding(Encoding::UTF_8).b
    end
  end

  def self.fill(parts, values)
    parts.each_with_index.map { |part, i| i.even? ? part : values[part] }.join
  end

  def self.encode(data, output)
    case output
    when "hex" then data.unpack1("H*")
    when "base64url" then Base64.urlsafe_encode64(data, padding: false)
    else Base64.strict_encode64(data)
    end
  end

  def self.stamp(ms, fmt)
    ms = ms.to_i
    case fmt
    when "unixms" then ms.to_s
    when "iso" then Time.at(ms / 1000, ms % 1000, :millisecond).utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ")
    else (ms / 1000).to_s
    end
  end

  def self.algorithm(name)
    "sha512" == name ? "SHA512" : "SHA256"
  end

  def self.digest(name, data)
    OpenSSL::Digest.new(algorithm(name)).digest(data)
  end

  def self.hmac(name, key, data)
    OpenSSL::HMAC.digest(algorithm(name), key, data)
  end

  # The type Net::HTTP gives a body sent without one.
  def self.with_body_type(fetchdef)
    headers = fetchdef["headers"]
    return fetchdef unless fetchdef["body"].is_a?(String) &&
                           ProjectNameUtilities.header_value(headers, "content-type").empty?
    fetchdef.merge("headers" => with_header(headers, "content-type", "application/x-www-form-urlencoded"))
  end

  # A copy, so the signature never lands in the spec a later attempt starts from.
  def self.with_header(headers, name, value)
    out = (headers.is_a?(Hash) ? headers : {}).reject { |k, _| k.to_s.downcase == name.downcase }
    out[name] = value
    out
  end
end
