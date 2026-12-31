# ProjectName SDK ratelimit feature
#
# Client-side rate limiting via a token bucket. Each request consumes a
# token; when the bucket is empty the request waits until the bucket refills
# at `rate` tokens per second (with capacity `burst`, default: `rate`). This
# keeps the client under a server's published quota rather than discovering
# it via 429s. The clock (`now`) and the wait (`sleep`) are injectable so the
# accounting can be tested deterministically without wall-clock timing.

defmodule ProjectName.Feature.Ratelimit do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F
  alias ProjectName.Origin

  def new do
    f = F.base("ratelimit")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)

    if active do
      opts = F.opts(f)
      rate = por(S.getprop(opts, "rate"), 5)
      burst = case S.getprop(opts, "burst") do nil -> rate; v -> v end
      S.setprop(f, "tokens", burst)
      S.setprop(f, "last", F.now(f))

      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")

      # A request to another origin is not the API's to pace.
      S.setprop(utility, "fetcher", fn fctx, url, fd ->
        if Origin.bare_of(fctx, url, fd) == nil and acquire(f, fd),
          do: F.aborted(fctx),
          else: inner.(fctx, url, fd)
      end)
    end

    nil
  end

  defp acquire(f, fetchdef) do
    opts = F.opts(f)
    rate = por(S.getprop(opts, "rate"), 5)
    burst = case S.getprop(opts, "burst") do nil -> rate; v -> v end

    # Refill, then reserve this call's token before any wait: a negative
    # count is the calls already queued, so overlapping calls pace in turn.
    tokens =
      F.locked(f, fn ->
        now = F.now(f)
        elapsed = now - S.getprop(f, "last")
        S.setprop(f, "last", now)
        tokens = min(burst, S.getprop(f, "tokens") + elapsed / 1000 * rate) - 1
        S.setprop(f, "tokens", tokens)
        tokens
      end)

    if tokens < 0 do
      wait_ms = ceil(-tokens / rate * 1000)
      track(f, wait_ms)
      F.wait(f, wait_ms, fetchdef)
    else
      false
    end
  end

  defp track(f, wait_ms) do
    client = S.getprop(f, "client")

    F.locked(f, fn ->
      track = F.track_node(client, "_ratelimit", S.jm(["throttled", 0, "waitMs", 0]))
      S.setprop(track, "throttled", S.getprop(track, "throttled") + 1)
      S.setprop(track, "waitMs", S.getprop(track, "waitMs") + wait_ms)
    end)
  end

  # Python `v or default`: falsy = nil, false, 0, 0.0, "".
  defp por(v, d) do
    if v == nil or v == false or v == 0 or v == "", do: d, else: v
  end
end
