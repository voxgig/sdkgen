# ProjectName SDK file transfers: what a request that moves a slot's bytes
# is held to beyond a record request: the redirect rule for other origins,
# connect and idle limits, a resend only from a reopen, and the bytes moved.

defmodule ProjectName.Transfer do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Context

  @connect 10000
  @idle 30000
  @loopback ["127.0.0.1", "[::1]", "::1", "localhost"]
  @idempotent ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"]

  # The transfer record a request carries: the fetch definition's mark, else
  # the call's own.
  def of(ctx, fetchdef \\ nil) do
    [S.getprop(fetchdef, "transfer"), S.getprop(ctx, "transfer"), S.getprop(S.getprop(ctx, "ctrl"), "transfer")]
    |> Enum.find(&S.ismap/1)
  end

  defp options(ctx) do
    opts = S.getprop(ctx, "options")
    opts = if S.ismap(opts), do: opts, else: S.getprop(S.getprop(ctx, "client"), "options")
    S.getpath(opts, "feature.binary")
  end

  defp limit(v, _dflt) when is_integer(v) and v >= 0 and v <= 9_007_199_254_740_991, do: v
  defp limit(_v, dflt), do: dflt

  # Zero switches a limit off.
  def limits(ctx) do
    o = options(ctx)
    %{connect: limit(S.getprop(o, "connect"), @connect), idle: limit(S.getprop(o, "idle"), @idle)}
  end

  def hosts(ctx) do
    list = S.getprop(options(ctx), "hosts")

    if S.islist(list) do
      for {_, h} <- H.entries(list), is_binary(h) and h != "", do: String.downcase(String.trim(h))
    else
      []
    end
  end

  def streamed?(body), do: body != nil and not is_binary(body) and Enumerable.impl_for(body) != nil

  def upload?(transfer, fetchdef),
    do: S.getprop(transfer, "direction") == "write" or S.getprop(fetchdef, "body") != nil

  # A method whose request may be sent again with the same effect, or one the
  # idempotency feature keyed.
  def idempotent?(ctx, fetchdef) do
    method = fetchdef |> S.getprop("method") |> H.or_("GET") |> to_string() |> String.upcase()
    key = S.getpath(S.getprop(ctx, "options"), "feature.idempotency.header")
    key = String.downcase(if is_binary(key) and key != "", do: key, else: "idempotency-key")

    method in @idempotent or
      Enum.any?(H.entries(S.getprop(fetchdef, "headers")), fn {k, _} -> String.downcase(to_string(k)) == key end)
  end

  # The bytes a transfer moved, for a record of it; never the bytes themselves.
  def moved(ctx) do
    t = of(ctx)

    if t != nil do
      count = S.getprop(t, "count")
      body = if S.getprop(t, "direction") == "read", do: S.getprop(t, "bytes"), else: S.getprop(S.getprop(ctx, "spec"), "body")

      bytes =
        cond do
          is_number(count) -> count
          is_binary(body) -> byte_size(body)
          is_struct(body, ProjectName.BodyPlan) -> ProjectName.BodyPlan.size(body) || 0
          true -> 0
        end

      %{slot: to_string(S.getprop(t, "slot") || ""), direction: to_string(S.getprop(t, "direction") || ""), bytes: bytes}
    end
  end

  # A capability URL on another origin is a secret from the moment it is
  # seen: the whole of it, and what its query carries.
  def register_capability(ctx, url) do
    uri = URI.parse(url)
    query = uri.query || ""
    add = fn v -> if is_binary(v) and v != "", do: ProjectName.Utility.clean_add(ctx, v) end
    add.(url)
    add.(to_string(uri.host) <> port_part(uri) <> to_string(uri.path) <> if(query == "", do: "", else: "?" <> query))
    add.(query)
    if query != "", do: Enum.each(URI.decode_query(query), fn {_, v} -> add.(v) end)
    :ok
  end

  defp port_part(%URI{port: port, scheme: scheme}) do
    if port == nil or URI.default_port(to_string(scheme)) == port, do: "", else: ":" <> Integer.to_string(port)
  end

  defp loopback?(uri), do: String.downcase(to_string(uri.host)) in @loopback

  defp origin(uri), do: {String.downcase(to_string(uri.scheme)), String.downcase(to_string(uri.host)), uri.port}

  # Why a file transfer may not take a redirect hop, or nil.
  def hop_refusal(ctx, transfer, fetchdef, from_url, to_url) do
    from = URI.parse(from_url)
    to = URI.parse(to_url)
    hosts = hosts(ctx)
    host = String.downcase(to_string(to.host))
    listed = host in hosts or (host <> port_part(to)) in hosts or "#{host}:#{to.port}" in hosts

    cond do
      to.scheme not in ["http", "https"] -> "it leaves http and https"
      from.scheme == "https" and to.scheme == "http" -> "it leaves https for http"
      origin(from) == origin(to) -> nil
      upload?(transfer, fetchdef) and not listed -> "an upload never follows a redirect to another origin"
      hosts != [] and not listed -> "its host is not one the binary feature's hosts option names"
      to.scheme == "http" and not listed and not (loopback?(from) and loopback?(to)) ->
        "another origin is reached only over https"
      true -> nil
    end
  end

  def redirect_refused(ctx, status, why) do
    Context.make_error(ctx, "binary_redirect_refused", "The file transfer was answered by a redirect (" <>
      to_string(status) <> ") that it does not follow: " <> why <> ".")
  end

  def timeout_error(ctx, kind, ms) do
    err =
      Context.make_error(ctx, "timeout", "File transfer " <>
        if(kind == "connect", do: "did not start within its connect timeout", else: "moved no byte within its idle timeout") <>
        " of " <> Integer.to_string(trunc(ms)) <> "ms")

    %{err | timeout: %{"kind" => kind, "ms" => trunc(ms)}}
  end
end
