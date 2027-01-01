# ProjectName SDK binary feature: resume plugin
#
# A save() that survives a broken body, and the token that resumes a kept
# partial in another call. What it needs of the feature it is handed as
# plain callables, so neither requires the other.
require 'json'
require 'uri'
require_relative '../../../../utility/transfer'

module ProjectNameBinaryResume
  ATTEMPTS = 5

  # Failures another attempt cannot mend.
  FINAL = ["binary_truncated", "binary_too_large", "binary_digest_mismatch",
    "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
    "binary_path_refused", "binary_exists", "request_aborted", "request_status",
    "binary_link_refused", "binary_link_missing", "binary_link_expired", "binary_link_failed"].freeze

  # Only a strong validator names one version of a file.
  def self.strong?(etag)
    etag.is_a?(String) && etag.strip.match?(/\A"[^"]*"\z/)
  end

  # A partial answer that continues a partial file: the same strong
  # validator, from the offset, to the end of the file. The file's length, or
  # nil where it does not continue; one not yet known is the answer's.
  def self.continues(env, res, offset, total, etag)
    return nil if res.nil? || res.status != 206 || !strong?(etag)
    range = ProjectNameUtilities.content_range(env["header_value"].call(res.headers, "content-range"))
    return nil if env["header_value"].call(res.headers, "etag").strip != etag ||
      range.nil? || range["first"] != offset
    stop = total || range["total"] || range["last"] + 1
    (total.nil? || range["total"] == total) && range["last"] == stop - 1 ? stop : nil
  end

  # A link signed anew names its file by another query. The token an error
  # carries holds the masked text of its URL.
  def self.same_link?(ctx, held, url)
    return held.nil? && url.nil? if held.nil? || url.nil?
    return true if held == url || held == ctx.utility.clean.call(ctx, url)
    a = URI.parse(held.to_s)
    b = URI.parse(url)
    ProjectNameUtilities.transfer_origin(a) == ProjectNameUtilities.transfer_origin(b) && a.path == b.path
  rescue URI::Error
    false
  end

  def self.invalid(ctx, why)
    ctx.make_error("binary_resume_invalid", "The resume token does not fit this download: #{why}.")
  end

  def self.whole?(n)
    n.is_a?(Integer) && n.abs <= ProjectNameUtilities::MAX_SAFE
  end

  # A token the caller kept, checked against the call that would use it.
  def self.check(ctx, token, call)
    token = token.transform_keys(&:to_s) if token.is_a?(Hash)
    raise invalid(ctx, "it is not a resume token") unless token.is_a?(Hash) && token["binary$"] == "resume"
    if token["entity"] != call["entity"] || token["slot"] != call["slot"]
      raise invalid(ctx, "it is for another entity or slot")
    end
    raise invalid(ctx, "it is for another record") unless ProjectNameUtilities.same_match?(ctx, token["match"], call["match"])
    raise invalid(ctx, "it is for a file at another link") unless same_link?(ctx, token["url"], call["url"])
    raise invalid(ctx, "it holds no strong validator") unless strong?(token["etag"])
    offset = token["offset"]
    size = token["size"]
    unless whole?(offset) && whole?(size) && 1 <= offset && offset < size
      raise invalid(ctx, "its offset is not within its size")
    end
    unless token["sha256"].is_a?(String) && token["sha256"].match?(/\A[A-Za-z0-9+\/]{43}=\z/)
      raise invalid(ctx, "it does not bind its partial file's content")
    end
    {
      "binary$" => "resume", "entity" => token["entity"], "match" => JSON.parse(JSON.generate(token["match"] || {})),
      "slot" => token["slot"], "part" => token["part"].to_s, "offset" => offset, "size" => size,
      "etag" => token["etag"], "sha256" => token["sha256"],
    }
  end

  # A download into a file that survives a broken body: asked again from the
  # verified offset with If-Range, appended where the answer is the same
  # version, restarted from zero where it is not, and never a file that joins
  # one version to another. Runs in the receive step, so the operation is still one.
  def self.receive(feature, env, ctx, response, transfer, expect, out)
    # Whatever leaves before the partial is settled, an exception or a
    # non-local exit, removes it.
    settled = false
    res = response
    opts = feature.options
    from = transfer["resumeFrom"]
    # A range the caller asked for is one answer, never resumed.
    attempts = !transfer["range"].nil? && from.nil? ? 1 :
      ProjectNameUtilities.numeric_option(opts["attempts"], ATTEMPTS, 1)
    restart = opts["restart"] != false
    header = env["header_value"]
    hasher = lambda do |digest|
      plugin = feature.plugins["digest"]
      digest.nil? || plugin.nil? ? nil : plugin["hasher"].call(digest["algorithm"])
    end
    shorts = {}.compare_by_identity

    etag = header.call(res.headers, "etag").strip
    total = expect["length"]
    digest = expect["digest"]
    offset = 0
    # A continuation's own digest: of its part, never of the file.
    part = nil
    owner = transfer["owner"] || ctx.entity
    name = owner.respond_to?(:get_name) ? owner.get_name : nil

    # An answer is let go once, whoever asks for it first.
    gone = {}.compare_by_identity
    let_go = lambda do |answer|
      next if gone.key?(answer)
      gone[answer] = true
      env["cancel_body"].call(answer)
    end

    fail = lambda do |failure|
      settled = true
      err = ProjectNameUtilities.body_failure(ctx, failure, offset, total)
      let_go.call(res)
      # A partial is kept only while it holds exactly the bytes its token binds.
      keep = transfer["keepPartial"] == true && 0 < offset && offset == out["size"].call &&
        strong?(etag) && !total.nil? && offset < total && err.code != "binary_digest_mismatch"
      if keep
        out["keep"].call
        token = {
          "binary$" => "resume", "entity" => name,
          "match" => JSON.parse(JSON.generate(owner.respond_to?(:match_get) ? owner.match_get : (ctx.match || {}))),
          "slot" => transfer["slot"], "part" => out["part"], "offset" => offset, "size" => total,
          "etag" => etag, "sha256" => out["sha256"].call,
        }
        url = feature.class.url_of(owner)
        unless url.nil?
          token["url"] = url
          ProjectNameUtilities.capability_forms(ctx, URI.parse(url)).each { |form| ctx.utility.clean_add.call(ctx, form) }
        end
        feature._keep_token(owner, transfer["slot"], token)
        err.resume = JSON.parse(JSON.generate(token))
      else
        out["abort"].call
        feature._drop_token(owner, transfer["slot"], out["part"])
      end
      raise err
    end

    # The Content-Digest a continuation offers, checked over its own bytes.
    part_of = lambda do |answer|
      offered = !ProjectNameUtilities.content_coding(answer.headers).empty? || feature.plugins["digest"].nil? ?
        nil : env["offered_digest"].call(header.call(answer.headers, "content-digest"))
      if !offered.nil? && offered["invalid"] == true
        fail.call(ctx.make_error("binary_digest_mismatch", "The server's #{offered['algorithm']} " \
          "digest is not a base64 value."))
      end
      part = offered.nil? ? nil : { "digest" => offered, "hash" => hasher.call(offered) }
    end

    # A whole answer (a 200) replaces whatever the partial held.
    whole = lambda do |answer, ex|
      out["truncate"].call
      offset = 0
      total = ex["length"]
      digest = ex["digest"]
      etag = header.call(answer.headers, "etag").strip
    end

    # A token's partial takes only its continuation, or a whole file where a
    # restart is allowed; anything else leaves it as it was.
    unless from.nil?
      if !continues(env, res, from["offset"], from["size"], from["etag"]).nil?
        offset = from["offset"]
        total = from["size"]
        digest = expect["coded"] == true ? nil :
          transfer["digest"] || env["offered_digest"].call(header.call(res.headers, "repr-digest"))
        if !digest.nil? && digest["invalid"] == true
          fail.call(ctx.make_error("binary_digest_mismatch", "The server's #{digest['algorithm']} " \
            "digest is not a base64 value."))
        end
        digest = nil if feature.plugins["digest"].nil?
        # Only a digest of the whole file can stand for it.
        if digest.nil? && opts["requireDigest"] == true
          settled = true
          let_go.call(res)
          out["keep"].call
          raise ctx.make_error("binary_digest_required", "The server offered no digest of the whole " \
            "file with the rest of it, and this SDK requires one (option " \
            "#{ProjectNameUtilities.feature_path("binary", "requireDigest")}).")
        end
        part_of.call(res)
        transfer["restarted"] = false
      elsif res.status == 206 || !restart
        settled = true
        let_go.call(res)
        out["keep"].call
        raise invalid(ctx, "the server answered a range other than the rest of the file") if res.status == 206
        raise ctx.make_error("binary_changed", "The file changed since the partial was kept.") if etag != from["etag"]
        raise invalid(ctx, "the server answered the whole file where the rest was asked for")
      else
        begin
          whole.call(res, expect)
        rescue StandardError => e
          fail.call(e)
        end
        transfer["restarted"] = true
      end
    end

    hash = hasher.call(digest)
    out["read"].call.each { |chunk| hash.update(chunk) } if !hash.nil? && 0 < offset
    transfer["total"] = total
    transfer["count"] = offset

    # One answer's body appended to the partial: nil when it is whole. The
    # answer is let go however its body ends, before the rest is asked for.
    drain = lambda do
      answer = res
      begin
        env["body_chunks"].call(answer).each do |chunk|
          if !total.nil? && total < offset + chunk.bytesize
            raise ctx.make_error("binary_truncated", "The server sent more than the #{total} bytes it declared.")
          end
          if !expect["cap"].nil? && expect["cap"] < offset + chunk.bytesize
            raise ctx.make_error("binary_too_large", "response: body is longer than " \
              "#{expect['capName']} (#{expect['cap']} bytes)")
          end
          hash&.update(chunk)
          part&.dig("hash")&.update(chunk)
          out["write"].call(chunk)
          offset += chunk.bytesize
          transfer["count"] = offset
          transfer["tick"].call(false)
          ProjectNameUtilities.binary_cancelled!(ctx)
        end
      rescue StandardError => e
        next e
      ensure
        let_go.call(answer)
      end
      if !total.nil? && offset != total
        short = ctx.make_error("binary_truncated", "The server sent #{offset} of the #{total} bytes it declared.")
        shorts[short] = true
        next short
      end
      nil
    end

    resumable = lambda do |err|
      code = err.is_a?(ProjectNameError) ? err.code.to_s : ""
      !err.nil? && (shorts.key?(err) || !FINAL.include?(code)) && !ProjectNameUtilities.binary_cancelled?(ctx)
    end

    # The rest of the file asked again, from what is verified so far: by its
    # link where it has one.
    again = lambda do
      range = "bytes=#{offset}-#{total.nil? ? '' : total - 1}"
      if transfer["again"].respond_to?(:call)
        begin
          next transfer["again"].call(ctx, { "range" => range, "if-range" => etag })
        rescue StandardError => e
          next e
        end
      end
      step = ctx.spec&.step
      fdef, ferr = ctx.utility.make_fetch_def.call(ctx)
      ctx.spec.step = step unless ctx.spec.nil?
      next ferr unless ferr.nil?
      headers = (fdef["headers"] || {}).reject { |k, _| ["range", "if-range"].include?(k.to_s.downcase) }
      headers["range"] = range
      headers["if-range"] = etag
      fdef["headers"] = headers
      begin
        got, gerr = feature._ready(ctx, transfer, fdef["method"], -> { ctx.utility.fetcher.call(ctx, fdef["url"], fdef) })
      rescue StandardError => e
        next e
      end
      unless gerr.nil?
        ProjectNameUtilities.cancel_body(got)
        next gerr.is_a?(Exception) ? gerr : RuntimeError.new(gerr.to_s)
      end
      got.is_a?(Hash) ? ProjectNameResponse.new(got) : nil
    end

    attempt = (transfer["attempt"] || 0) + 1
    transfer["attempt"] = attempt
    failure = drain.call
    until failure.nil?
      fail.call(failure) if !resumable.call(failure) || offset.zero? || !strong?(etag) || attempts <= attempt

      loop do
        transfer["attempt"] = attempt + 1
        nxt = again.call
        attempt = transfer["attempt"]
        if nxt.nil? || nxt.is_a?(Exception)
          fail.call(nxt || failure) if attempts <= attempt || (!nxt.nil? && !resumable.call(nxt))
          next
        end

        if nxt.status == 206
          res = nxt
          stop = continues(env, nxt, offset, total, etag)
          if stop.nil?
            fail.call(ctx.make_error("binary_truncated", "The server answered a resume with a range " \
              "other than the rest of the file."))
          end
          total = stop
          transfer["total"] = total
          begin
            ProjectNameUtilities.answered_file(ctx, nxt.headers, opts["identity"] != false, transfer["media"])
          rescue StandardError => e
            fail.call(e)
          end
          part_of.call(nxt)
          transfer["restarted"] = false
          break
        end

        if nxt.status == 200
          answered = header.call(nxt.headers, "etag").strip
          if !restart && answered != etag
            res = nxt
            fail.call(ctx.make_error("binary_changed", "The file changed during the download, and " \
              "this SDK does not restart one (option restart: false)."))
          end
          ex = nil
          asked = transfer["range"]
          transfer["range"] = nil
          begin
            ex = feature._expect(ctx, nxt, transfer, "sink")
          rescue StandardError => e
            res = nxt
            fail.call(e)
          ensure
            transfer["range"] = asked
          end
          res = nxt
          part = nil
          begin
            whole.call(nxt, ex)
          rescue StandardError
            # Raised as it is: the unsettled exit lets the answer and the
            # partial go, and a token naming the partial goes too.
            feature._drop_token(owner, transfer["slot"], out["part"])
            raise
          end
          expect = ex
          hash = hasher.call(digest)
          transfer["total"] = total
          transfer["count"] = 0
          transfer["restarted"] = true
          break
        end

        res = nxt
        fail.call(ctx.make_error("binary_truncated", "The download broke at #{offset}" \
          "#{total.nil? ? '' : " of #{total}"} bytes, and a resume was answered with status #{nxt.status}."))
      end
      failure = drain.call
    end

    if !part.nil? && !part["hash"].nil? && part["hash"].digest != part["digest"]["value"]
      fail.call(ctx.make_error("binary_digest_mismatch", "The rest of the file does not match its " \
        "#{part['digest']['algorithm']} digest."))
    end

    info = transfer["info"] || {}
    if !hash.nil?
      if hash.digest != digest["value"]
        fail.call(ctx.make_error("binary_digest_mismatch", "The file does not match its " \
          "#{digest['algorithm']} digest."))
      end
      transfer["info"] = info.merge("digest" => { "algorithm" => digest["algorithm"], "verified" => true })
    elsif !digest.nil?
      transfer["info"] = info.merge("digest" => { "algorithm" => digest["algorithm"], "verified" => false })
    end

    settled = true
    begin
      out["commit"].call
    rescue StandardError
      out["abort"].call
      raise
    end
    feature._drop_token(owner, transfer["slot"], out["part"])
  ensure
    unless settled
      begin
        out["abort"].call
      rescue StandardError
        nil
      end
      let_go.call(res)
    end
  end
end

ProjectNameBinaryResumePlugin = {
  "name" => "resume",
  "check" => ->(ctx, token, call) { ProjectNameBinaryResume.check(ctx, token, call) },
  "receive" => lambda { |feature, env, ctx, response, transfer, expect, out|
    ProjectNameBinaryResume.receive(feature, env, ctx, response, transfer, expect, out)
  },
}.freeze
