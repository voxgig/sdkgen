# ProjectName SDK retry feature
#
# Automatic retry of transient failures with exponential backoff + jitter.
# Wraps the active transport so one operation may make several attempts. A
# failure is retryable when the transport errors/raises, or responds with a
# retryable status. `sleep` is injectable for deterministic tests.

defmodule ProjectName.Feature.Retry do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature, as: F

  @statuses [408, 425, 429, 500, 502, 503, 504]

  # The SDK's own refusals: another attempt would be refused the same way.
  @refused ~w(binary_redirect_refused binary_source_refused binary_source_spent
    fetch_getonly_block fetch_invalid fetch_mode_block fetch_test_block fetch_tls
    hmac_body hmac_credential hmac_secret request_aborted)

  def new do
    f = F.base("retry")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)

    if active do
      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")
      S.setprop(utility, "fetcher", fn fctx, url, fd -> with_retry(f, fctx, url, fd, inner) end)
    end

    nil
  end

  defp with_retry(f, ctx, url, fetchdef, inner) do
    opts = F.opts(f)
    retries = case S.getprop(opts, "retries") do nil -> 2; v -> trunc(v) end
    min_delay = H.or_(S.getprop(opts, "minDelay"), 50)
    max_delay = H.or_(S.getprop(opts, "maxDelay"), 2000)
    factor = H.or_(S.getprop(opts, "factor"), 2)

    loop(f, ctx, url, fetchdef, inner, opts, retries, min_delay, max_delay, factor, 0)
  end

  defp loop(f, ctx, url, fetchdef, inner, opts, retries, min_delay, max_delay, factor, attempt) do
    {res, err, raised} =
      try do
        {r, e} = inner.(ctx, url, fetchdef)
        {r, e, nil}
      rescue
        e -> {nil, nil, e}
      end

    # A stream body is sent again only from its reopen, and only where the
    # request may be repeated; nothing buffers it.
    streamed = ProjectName.Transfer.streamed?(S.getprop(fetchdef, "body"))
    reopen = S.getprop(fetchdef, "reopen")

    cond do
      F.aborted?(fetchdef) or not retryable(opts, res, err, raised) or attempt >= retries ->
        if raised != nil, do: raise(raised), else: {res, err}

      streamed and not ProjectName.Transfer.idempotent?(ctx, fetchdef) ->
        if raised != nil, do: raise(raised), else: {res, err}

      streamed and not is_function(reopen, 0) ->
        if err != nil, do: ProjectName.Transfer.cancel_body(res)
        {nil, spent(ctx, res, err || raised)}

      true ->
        wait = backoff(opts, res, attempt, min_delay, max_delay, factor)
        track(f, ctx, attempt + 1, res, err, raised, wait)
        # A transport may return an answer beside its error.
        if err != nil, do: ProjectName.Transfer.cancel_body(res)

        if F.wait(f, wait, fetchdef) do
          F.aborted(ctx)
        else
          fetchdef =
            if streamed do
              again = S.clone(fetchdef)
              S.setprop(again, "body", reopen.())
              again
            else
              fetchdef
            end

          loop(f, ctx, url, fetchdef, inner, opts, retries, min_delay, max_delay, factor, attempt + 1)
        end
    end
  end

  defp spent(ctx, res, failure) do
    failed = if failure != nil, do: err_str(failure), else: "status #{S.getprop(res, "status")}"

    err =
      ProjectName.Context.make_error(ctx, "binary_source_spent", "The request failed (" <> to_string(failed) <>
        ") and is not retried: its body is a stream, which cannot be sent again.")

    %{err | cause: failure || res}
  end

  defp retryable(opts, res, err, raised) do
    cond do
      raised != nil or err != nil -> not refused?(raised || err)
      res == nil -> true
      true ->
        status = if S.ismap(res), do: S.getprop(res, "status"), else: nil

        if not is_number(status) or is_boolean(status) do
          false
        else
          statuses =
            case S.getprop(opts, "statuses") do
              nil -> S.jt(@statuses)
              given -> given
            end

          Enum.member?(struct_list(statuses), trunc(status))
        end
    end
  end

  defp refused?(%ProjectName.Error{code: code}), do: code in @refused
  defp refused?(_failure), do: false

  defp struct_list(v) do
    if S.islist(v) do
      n = S.size(v)
      if n == 0, do: [], else: Enum.map(0..(n - 1), fn i -> S.getelem(v, i) end)
    else
      v
    end
  end

  defp backoff(opts, res, attempt, min_delay, max_delay, factor) do
    ra = retry_after(res)

    if ra != nil do
      min(max_delay, ra)
    else
      base = min_delay * :math.pow(factor, attempt)
      jitter = if S.getprop(opts, "jitter") == false, do: 0, else: trunc(:rand.uniform() * min_delay)
      min(max_delay, trunc(base) + jitter)
    end
  end

  defp retry_after(res) do
    if not S.ismap(res) do
      nil
    else
      headers = S.getprop(res, "headers")

      if not S.ismap(headers) do
        nil
      else
        val = F.header_get(headers, "retry-after")

        if val == nil, do: nil, else: retry_after_ms(to_string(val), System.system_time(:millisecond))
      end
    end
  end

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @imf_fixdate ~r/\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT\z/

  # RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else nil.
  def retry_after_ms(value, now) do
    s = String.replace(value, ~r/\A[ \t]+|[ \t]+\z/, "")

    cond do
      s =~ ~r/\A[0-9]+\z/ ->
        String.to_integer(s) * 1000

      true ->
        with [_, day, mon, year, hour, minute, sec] <- Regex.run(@imf_fixdate, s),
             mi when mi != nil <- Enum.find_index(@months, &(&1 == mon)),
             [d, y, hh, mm, ss] = Enum.map([day, year, hour, minute, sec], &String.to_integer/1),
             true <- d >= 1 and d <= 31 and hh <= 23 and mm <= 59 and ss <= 60,
             {:ok, date} <- Date.new(y, mi + 1, d) do
          at = (Date.diff(date, ~D[1970-01-01]) * 86_400 + hh * 3600 + mm * 60 + ss) * 1000
          max(0, at - now)
        else
          _ -> nil
        end
    end
  end

  defp track(f, ctx, attempt, res, err, raised, wait) do
    client = S.getprop(f, "client")
    status = if S.ismap(res), do: S.getprop(res, "status"), else: nil

    error =
      cond do
        raised != nil -> F.clean(ctx, Exception.message(raised))
        err != nil -> F.clean(ctx, err_str(err))
        true -> nil
      end

    entry = S.jm(["attempt", attempt, "status", status, "error", error, "wait", wait])

    F.locked(f, fn ->
      track = F.track_node(client, "_retry", S.jm(["attempts", 0, "retries", S.jt([])]))
      S.setprop(track, "attempts", S.getprop(track, "attempts") + 1)
      F.push_record(f, S.getprop(track, "retries"), entry)
    end)
  end

  defp err_str(e) do
    cond do
      match?(%ProjectName.Error{}, e) -> e.msg
      is_exception(e) -> Exception.message(e)
      is_binary(e) -> e
      true -> S.stringify(e)
    end
  end
end
