# ProjectName SDK binary feature, resume plugin: a broken save() asked again
# from where it stopped with If-Range, restarted where the file changed, never
# joining two versions; and the token that resumes a kept partial later. The
# feature hands it what it needs as plain functions (`env`).

defmodule ProjectName.Feature.Binary.Plugin.Resume do
  alias Voxgig.Struct, as: S
  alias ProjectName.{Context, Transfer}

  @attempts 5

  # Failures another attempt cannot mend.
  @final ["binary_truncated", "binary_too_large", "binary_digest_mismatch", "binary_type_unexpected",
    "binary_changed", "binary_range_ignored", "binary_resume_invalid", "binary_path_refused",
    "binary_exists", "request_aborted"]

  def plugin, do: %{name: "resume", check: &check/3, receive: &receive_body/6}

  # Only a strong validator names one version of a file.
  defp strong?(etag), do: is_binary(etag) and Regex.match?(~r/^"[^"]*"\z/, String.trim(etag))

  # A partial answer that continues a partial file: the same strong
  # validator, from the offset, to the end of the file. The file's length, or
  # nil where it does not continue; one not yet known is the answer's.
  defp continues(env, res, offset, total, etag) do
    headers = S.getprop(res, "headers")
    range = Transfer.content_range(env.header.(headers, "content-range"))

    if S.getprop(res, "status") == 206 and strong?(etag) and String.trim(env.header.(headers, "etag")) == etag and
         range != nil and range.first == offset do
      len = total || range.total || range.last + 1
      if (total == nil or range.total == total) and range.last == len - 1, do: len
    end
  end

  defp invalid(ctx, why),
    do: Context.make_error(ctx, "binary_resume_invalid", "The resume token does not fit this download: " <> why <> ".")

  # A token the caller kept, checked against the call that would use it.
  def check(ctx, token, call) do
    t = if is_map(token), do: token, else: %{}
    match = call.match || %{}
    # The token an error carries is a cleaned copy, its match too.
    matches = Enum.map([match, ProjectName.Utility.clean(ctx, match)], &Transfer.plain/1)

    cond do
      t["binary$"] != "resume" ->
        raise invalid(ctx, "it is not a resume token")

      t["entity"] != call.entity or t["slot"] != call.slot ->
        raise invalid(ctx, "it is for another entity or slot")

      Transfer.plain(t["match"] || %{}) not in matches ->
        raise invalid(ctx, "it is for another record")

      not strong?(t["etag"]) ->
        raise invalid(ctx, "it holds no strong validator")

      not (is_integer(t["offset"]) and is_integer(t["size"]) and t["offset"] >= 1 and t["size"] > t["offset"] and
               t["size"] <= Transfer.safe()) ->
        raise invalid(ctx, "its offset is not within its size")

      not (is_binary(t["sha256"]) and Regex.match?(~r/^[A-Za-z0-9+\/]{43}=\z/, t["sha256"])) ->
        raise invalid(ctx, "it does not bind its partial file's content")

      true ->
        %{"binary$" => "resume", "entity" => t["entity"], "match" => Transfer.plain(t["match"] || %{}),
          "slot" => t["slot"], "part" => t["part"], "offset" => t["offset"], "size" => t["size"],
          "etag" => t["etag"], "sha256" => t["sha256"]}
    end
  end

  def receive_body(env, ctx, response, transfer, expect, out) do
    from = S.getprop(transfer, "resumeFrom")

    # A range the caller asked for is one answer, never resumed.
    attempts =
      if S.getprop(transfer, "range") != nil and from == nil,
        do: 1,
        else: Transfer.numeric_option(env.option.("attempts"), @attempts, 1)

    s = %{
      env: env,
      ctx: ctx,
      transfer: transfer,
      out: out,
      st: out.state,
      res: once(response),
      etag: String.trim(env.header.(S.getprop(response, "headers"), "etag")),
      total: expect.length,
      digest: expect.digest,
      expect: expect,
      offset: 0,
      # A continuation's own digest: of its part, never of the file.
      part: nil,
      hash: nil,
      attempts: attempts
    }

    s = if from == nil, do: s, else: from_token(s, from)
    s = %{s | hash: hasher(s, s.digest)}

    s =
      if s.hash != nil and s.offset > 0,
        do: %{s | hash: Enum.reduce(out.read.(s.st), s.hash, fn chunk, h -> h.update.(h, chunk) end)},
        else: s

    S.setprop(transfer, "total", s.total)
    S.setprop(transfer, "count", s.offset)
    attempt(s, 1)
  end

  defp hasher(s, digest), do: if(digest == nil or s.env.hasher == nil, do: nil, else: s.env.hasher.(digest["algorithm"]))

  defp restart?(s), do: s.env.option.("restart") != false

  # A response's release runs once, whoever asks for it first.
  defp once(res) do
    release = if S.ismap(res), do: S.getprop(res, "cancel")

    if is_function(release, 0) do
      done = :atomics.new(1, [])
      S.setprop(res, "cancel", fn -> if :atomics.compare_exchange(done, 1, 0, 1) == :ok, do: release.() end)
    end

    res
  end

  # An answer the loop leaves behind is let go as it is replaced.
  defp adopt(s, next) do
    s.env.cancel.(s.res)
    %{s | res: once(next)}
  end

  # A token's partial takes only its continuation, or a whole file where a
  # restart is allowed; anything else leaves it as it was.
  defp from_token(s, from) do
    %{env: env, res: res, ctx: ctx} = s
    headers = S.getprop(res, "headers")

    cond do
      continues(env, res, from["offset"], from["size"], from["etag"]) != nil ->
        s = %{s | offset: from["offset"], total: from["size"]}
        digest = if s.expect.coded == true, do: nil, else: env.offered_digest.(env.header.(headers, "repr-digest"))

        if digest != nil and digest["invalid"] == true do
          fail(s, Context.make_error(ctx, "binary_digest_mismatch", "The server's " <> digest["algorithm"] <>
            " digest is not a base64 value."))
        end

        digest = if env.hasher == nil, do: nil, else: digest

        # Only a digest of the whole file can stand for it.
        if digest == nil and env.option.("requireDigest") == true do
          env.cancel.(res)
          s.out.keep.(s.st)
          raise Context.make_error(ctx, "binary_digest_required", "The server offered no digest of the whole " <>
            "file with the rest of it, and this SDK requires one (option " <>
            ProjectName.Option.feature_path("binary", "requireDigest") <> ").")
        end

        S.setprop(s.transfer, "restarted", false)
        part_of(%{s | digest: digest}, res)

      S.getprop(res, "status") == 206 or not restart?(s) ->
        env.cancel.(res)
        s.out.keep.(s.st)

        err =
          cond do
            S.getprop(res, "status") == 206 -> invalid(ctx, "the server answered a range other than the rest of the file")
            s.etag != from["etag"] -> Context.make_error(ctx, "binary_changed", "The file changed since the partial was kept.")
            true -> invalid(ctx, "the server answered the whole file where the rest was asked for")
          end

        raise err

      true ->
        s =
          try do
            whole(s, res, s.expect)
          rescue
            e -> fail(s, e)
          end

        S.setprop(s.transfer, "restarted", true)
        s
    end
  end

  # The Content-Digest a continuation offers, checked over its own bytes.
  defp part_of(s, answer) do
    headers = S.getprop(answer, "headers")

    offered =
      if Transfer.content_coding(headers) != "" or s.env.hasher == nil,
        do: nil,
        else: s.env.offered_digest.(s.env.header.(headers, "content-digest"))

    if offered != nil and offered["invalid"] == true do
      fail(s, Context.make_error(s.ctx, "binary_digest_mismatch", "The server's " <> offered["algorithm"] <>
        " digest is not a base64 value."))
    end

    %{s | part: if(offered == nil, do: nil, else: %{digest: offered, hash: hasher(s, offered)})}
  end

  # A whole answer (a 200) replaces whatever the partial held.
  defp whole(s, answer, ex) do
    %{s | st: s.out.truncate.(s.st), offset: 0, total: ex.length, digest: ex.digest,
      etag: String.trim(s.env.header.(S.getprop(answer, "headers"), "etag"))}
  end

  # A final failure: the partial kept with its token where the caller asked
  # and a later request could continue it, else removed.
  defp fail(s, failure) do
    %{env: env, out: out, transfer: transfer} = s
    err = Transfer.body_failure(s.ctx, failure, s.offset, s.total)
    env.cancel.(s.res)
    slot = S.getprop(transfer, "slot")

    # A partial is kept only while it holds exactly the bytes its token binds.
    keep =
      S.getprop(transfer, "keepPartial") == true and s.offset > 0 and s.offset == out.size.(s.st) and
        strong?(s.etag) and s.total != nil and s.offset < s.total and err.code != "binary_digest_mismatch"

    if keep do
      out.keep.(s.st)

      token = %{"binary$" => "resume", "entity" => env.entity, "match" => env.match, "slot" => slot,
        "part" => out.part, "offset" => s.offset, "size" => s.total, "etag" => s.etag, "sha256" => out.sha256.(s.st)}

      env.keep_token.(slot, token)
      raise %{err | resume: token}
    else
      out.abort.(s.st)
      env.drop_token.(slot, out.part)
      raise err
    end
  end

  defp aborted?(ctx) do
    signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
    is_function(signal, 0) and signal.() == true
  end

  defp code(%ProjectName.Error{code: code}), do: to_string(code)
  defp code(_), do: ""

  defp resumable?(s, err), do: code(err) not in @final and not aborted?(s.ctx)

  # One step of a body read by hand, so the bytes so far stay in hand when a
  # read fails.
  defp pull({:start, enum}), do: Enumerable.reduce(enum, {:cont, nil}, fn x, _ -> {:suspend, x} end)
  defp pull({:cont, k}), do: k.({:cont, nil})

  defp let_go({:cont, k}) do
    k.({:halt, nil})
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp let_go(_), do: :ok

  # One answer's body appended to the partial: {:ok, s} when it is whole,
  # {:short, err, s} when it ended early, {:failed, err, s} otherwise. The
  # answer is let go however its body ends, before the rest is asked for.
  defp drain(s) do
    answer = s.res

    try do
      drain(s, {:start, s.env.body_chunks.(answer)})
    after
      s.env.cancel.(answer)
    end
  end

  defp drain(s, cursor) do
    step =
      try do
        pull(cursor)
      rescue
        e -> {:failed, e}
      catch
        :exit, reason -> {:failed, RuntimeError.exception("body read exited: " <> inspect(reason))}
      end

    case step do
      {:suspended, chunk, k} ->
        case take(s, IO.iodata_to_binary(chunk)) do
          {:ok, s} ->
            drain(s, {:cont, k})

          {:failed, err, s} ->
            let_go({:cont, k})
            {:failed, err, s}
        end

      {:failed, e} ->
        {:failed, e, s}

      _ when s.total != nil and s.offset != s.total ->
        {:short, Context.make_error(s.ctx, "binary_truncated", "The server sent #{s.offset} of the #{s.total} bytes it declared."), s}

      _ ->
        {:ok, s}
    end
  end

  defp take(s, chunk) do
    %{ctx: ctx, expect: ex} = s
    n = byte_size(chunk)

    cond do
      aborted?(ctx) ->
        {:failed, ProjectName.Utility.aborted(ctx), s}

      s.total != nil and s.total < s.offset + n ->
        {:failed, Context.make_error(ctx, "binary_truncated", "The server sent more than the #{s.total} bytes it declared."), s}

      is_number(ex.cap) and ex.cap < s.offset + n ->
        {:failed, Context.make_error(ctx, "binary_too_large", "response: body is longer than " <> ex.cap_name <>
          " (#{trunc(ex.cap)} bytes)"), s}

      true ->
        try do
          st = s.out.write.(s.st, chunk)
          hash = if s.hash == nil, do: nil, else: s.hash.update.(s.hash, chunk)
          part = if s.part == nil or s.part.hash == nil, do: s.part, else: %{s.part | hash: s.part.hash.update.(s.part.hash, chunk)}
          s = %{s | st: st, hash: hash, part: part, offset: s.offset + n}
          S.setprop(s.transfer, "count", s.offset)
          S.getprop(s.transfer, "tick").(false)
          {:ok, s}
        rescue
          e -> {:failed, e, s}
        end
    end
  end

  # Each answer drained in turn: a failure after the first byte, with a
  # strong validator and attempts left, asks for the rest again.
  defp attempt(s, n) do
    S.setprop(s.transfer, "attempt", n)

    case drain(s) do
      {:ok, s} ->
        finish(s)

      {kind, failure, s} ->
        if (kind != :short and not resumable?(s, failure)) or s.offset == 0 or not strong?(s.etag) or s.attempts <= n,
          do: fail(s, failure)

        again(s, n, failure)
    end
  end

  # The rest of the file asked again, from what is written so far.
  defp again(s, n, failure) do
    n = n + 1
    S.setprop(s.transfer, "attempt", n)
    next = request(s)

    cond do
      not S.ismap(next) ->
        if s.attempts <= n or (next != nil and not resumable?(s, next)), do: fail(s, next || failure)
        again(s, n, failure)

      S.getprop(next, "status") == 206 ->
        s = adopt(s, next)
        len = continues(s.env, next, s.offset, s.total, s.etag)

        if len == nil do
          fail(s, Context.make_error(s.ctx, "binary_truncated", "The server answered a resume with a range " <>
            "other than the rest of the file."))
        end

        s = %{s | total: len}
        S.setprop(s.transfer, "total", len)

        try do
          Transfer.answered_file(s.ctx, S.getprop(next, "headers"), s.env.option.("identity") != false)
        rescue
          e -> fail(s, e)
        end

        s = part_of(s, next)
        S.setprop(s.transfer, "restarted", false)
        attempt(s, n)

      S.getprop(next, "status") == 200 ->
        answered = String.trim(s.env.header.(S.getprop(next, "headers"), "etag"))
        s = adopt(s, next)

        if not restart?(s) and answered != s.etag do
          fail(s, Context.make_error(s.ctx, "binary_changed", "The file changed during the download, and " <>
            "this SDK does not restart one (option restart: false)."))
        end

        asked = S.getprop(s.transfer, "range")
        S.setprop(s.transfer, "range", nil)

        ex =
          try do
            s.env.expect.(s.ctx, next, s.transfer)
          rescue
            e -> fail(s, e)
          after
            S.setprop(s.transfer, "range", asked)
          end

        s =
          try do
            whole(%{s | part: nil, expect: ex}, next, ex)
          rescue
            e ->
              # Raised as it is, past fail(): the answer in hand and the partial
              # are still let go.
              s.env.cancel.(s.res)
              s.out.abort.(s.st)
              s.env.drop_token.(S.getprop(s.transfer, "slot"), s.out.part)
              reraise e, __STACKTRACE__
          end

        s = %{s | hash: hasher(s, s.digest)}
        S.setprop(s.transfer, "total", s.total)
        S.setprop(s.transfer, "count", 0)
        S.setprop(s.transfer, "restarted", true)
        attempt(s, n)

      true ->
        fail(adopt(s, next), Context.make_error(s.ctx, "binary_truncated", "The download broke at #{s.offset}" <>
          if(s.total == nil, do: "", else: " of #{s.total}") <> " bytes, and a resume was answered with status " <>
          to_string(S.getprop(next, "status")) <> "."))
    end
  end

  # Through the transport seam, so retry, timeout, netsim and the test mock
  # all apply: the answer, or what failed.
  defp request(s) do
    ctx = s.ctx

    case ProjectName.Utility.make_fetch_def(ctx) do
      {nil, err} ->
        err

      {def, _} ->
        headers = S.jm([])

        Enum.each(ProjectName.Helpers.entries(S.getprop(def, "headers") || S.jm([])), fn {k, v} ->
          if String.downcase(to_string(k)) not in ["range", "if-range"], do: S.setprop(headers, k, v)
        end)

        S.setprop(headers, "range", "bytes=#{s.offset}-" <> if(s.total == nil, do: "", else: "#{s.total - 1}"))
        S.setprop(headers, "if-range", s.etag)
        S.setprop(def, "headers", headers)

        try do
          case ProjectName.Utility.fetcher(ctx, S.getprop(def, "url"), def) do
            {res, nil} ->
              res

            # A transport may return an answer beside its error.
            {res, err} ->
              s.env.cancel.(res)
              err
          end
        rescue
          e -> e
        end
    end
  end

  defp finish(s) do
    %{ctx: ctx, transfer: transfer} = s

    if s.part != nil and s.part.hash != nil and s.part.hash.final.(s.part.hash) != s.part.digest["value"] do
      fail(s, Context.make_error(ctx, "binary_digest_mismatch", "The rest of the file does not match its " <>
        s.part.digest["algorithm"] <> " digest."))
    end

    info = S.getprop(transfer, "info") || %{}

    cond do
      s.hash != nil ->
        if s.hash.final.(s.hash) != s.digest["value"] do
          fail(s, Context.make_error(ctx, "binary_digest_mismatch", "The file does not match its " <>
            s.digest["algorithm"] <> " digest."))
        end

        S.setprop(transfer, "info", Map.put(info, "digest", %{"algorithm" => s.digest["algorithm"], "verified" => true}))

      s.digest != nil ->
        S.setprop(transfer, "info", Map.put(info, "digest", %{"algorithm" => s.digest["algorithm"], "verified" => false}))

      true ->
        :ok
    end

    s.out.commit.(s.st)
    s.env.drop_token.(S.getprop(transfer, "slot"), s.out.part)
    :ok
  end
end
