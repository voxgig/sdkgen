# ProjectName SDK utility: transfer_utility
require 'uri'
require_relative 'struct/voxgig_struct'
require_relative '../core/error'

module ProjectNameUtilities
  # A file transfer is bounded by connect and idle time, never by a deadline
  # on the whole exchange.
  TRANSFER_CONNECT = 10000
  TRANSFER_IDLE = 30000
  TRANSFER_LOOPBACK = ["127.0.0.1", "[::1]", "::1", "localhost"].freeze
  TRANSFER_IDEMPOTENT = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"].freeze

  # The transfer record a request carries: the fetch definition's mark, else
  # the call's own.
  def self.transfer_of(ctx, fetchdef = nil)
    found = fetchdef.is_a?(Hash) ? fetchdef["transfer"] : nil
    found ||= ctx.transfer if ctx.respond_to?(:transfer)
    found ||= ctx.ctrl.transfer if ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:transfer)
    found
  end

  def self.binary_options(ctx)
    options = ctx.respond_to?(:options) ? ctx.options : nil
    options = ctx.client.options_map if !options.is_a?(Hash) && ctx.respond_to?(:client) &&
      ctx.client.respond_to?(:options_map)
    found = ProjectNameStruct.getpath(options, "feature.binary")
    found.is_a?(Hash) ? found : {}
  end

  def self.transfer_limit(value, fallback)
    n = Float(value.to_s, exception: false)
    !value.nil? && !n.nil? && n.finite? && n >= 0 ? n : fallback
  end

  # Zero switches a limit off.
  def self.transfer_limits(ctx)
    opts = binary_options(ctx)
    {
      "connect" => transfer_limit(opts["connect"], TRANSFER_CONNECT),
      "idle" => transfer_limit(opts["idle"], TRANSFER_IDLE),
    }
  end

  def self.transfer_hosts(ctx)
    hosts = binary_options(ctx)["hosts"]
    return [] unless hosts.is_a?(Array)
    hosts.select { |h| h.is_a?(String) && !h.empty? }.map { |h| h.strip.downcase }
  end

  def self.transfer_upload?(transfer, fetchdef)
    (transfer.is_a?(Hash) && transfer["direction"] == "write") ||
      (fetchdef.is_a?(Hash) && !fetchdef["body"].nil?)
  end

  # The bytes a transfer moved, for a record of it; never the bytes themselves.
  def self.transfer_moved(ctx)
    transfer = transfer_of(ctx)
    return nil unless transfer.is_a?(Hash)
    bytes = transfer["count"]
    unless bytes.is_a?(Numeric)
      body = transfer["direction"] == "read" ? transfer["bytes"] :
        (ctx.respond_to?(:spec) && ctx.spec ? ctx.spec.body : nil)
      bytes = if body.is_a?(String)
                body.bytesize
              elsif body.respond_to?(:size) && body.size.is_a?(Integer)
                body.size
              else
                0
              end
    end
    { "slot" => transfer["slot"].to_s, "direction" => transfer["direction"].to_s, "bytes" => bytes }
  end

  # A capability URL on another origin is a secret from the moment it is
  # seen: the whole of it, and what its query carries.
  def self.register_capability(ctx, uri)
    add = ctx.respond_to?(:utility) && ctx.utility ? ctx.utility.clean_add : nil
    return unless add.respond_to?(:call)
    add.call(ctx, uri.to_s)
    hostport = uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}"
    add.call(ctx, "#{hostport}#{uri.path}#{uri.query.nil? ? '' : '?' + uri.query}")
    return if uri.query.nil? || uri.query.empty?
    add.call(ctx, uri.query)
    URI.decode_www_form(uri.query).each { |_k, v| add.call(ctx, v) }
  rescue ArgumentError
    nil
  end

  def self.transfer_origin(uri)
    [uri.scheme.to_s.downcase, uri.host.to_s.downcase, uri.port]
  end

  def self.loopback?(uri)
    TRANSFER_LOOPBACK.include?(uri.host.to_s.downcase)
  end

  # Why a file transfer may not take a redirect hop, or nil.
  def self.hop_refusal(ctx, transfer, fetchdef, from, to)
    return "it leaves http and https" unless ["http", "https"].include?(to.scheme.to_s.downcase)
    return "it leaves https for http" if from.scheme == "https" && to.scheme == "http"
    return nil if transfer_origin(from) == transfer_origin(to)
    hosts = transfer_hosts(ctx)
    host = to.host.to_s.downcase
    listed = hosts.include?(host) || hosts.include?("#{host}:#{to.port}")
    if transfer_upload?(transfer, fetchdef) && !listed
      return "an upload never follows a redirect to another origin"
    end
    if !hosts.empty? && !listed
      return "its host is not one the binary feature's hosts option names"
    end
    if to.scheme == "http" && !listed && !(loopback?(from) && loopback?(to))
      return "another origin is reached only over https"
    end
    nil
  end

  def self.redirect_refused(ctx, status, why)
    ctx.make_error("binary_redirect_refused", "The file transfer was answered by a redirect " \
      "(#{status}) that it does not follow: #{why}.")
  end

  # A method whose request may be sent again with the same effect, or one the
  # idempotency feature keyed.
  def self.idempotent?(ctx, fetchdef)
    method = (fetchdef["method"] || "GET").to_s.upcase
    return true if TRANSFER_IDEMPOTENT.include?(method)
    opts = ctx.respond_to?(:options) ? ctx.options : nil
    name = (ProjectNameStruct.getpath(opts, "feature.idempotency.header") || "idempotency-key").to_s.downcase
    (fetchdef["headers"] || {}).keys.any? { |k| k.to_s.downcase == name }
  end

  def self.stream_body?(body)
    !body.nil? && !body.is_a?(String) && (body.respond_to?(:read) || body.respond_to?(:each))
  end

  # The body for another attempt: a stream only from its reopen, never a
  # stream read twice and never one buffered to make it re-sendable.
  def self.resend_body(fetchdef)
    body = fetchdef["body"]
    return { "body" => body, "spent" => false } unless stream_body?(body)
    reopen = fetchdef["reopen"]
    return { "body" => reopen.call, "spent" => false } if reopen.respond_to?(:call)
    { "spent" => true }
  end

  def self.timeout_error(kind, ms)
    err = ProjectNameError.new("File transfer " + (kind == "connect" ?
      "did not start within its connect timeout" : "moved no byte within its idle timeout") +
      " of #{ms.to_i}ms", code: "timeout")
    err.timeout = { "kind" => kind, "ms" => ms.to_i }
    err
  end
end
