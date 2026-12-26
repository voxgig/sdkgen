# ProjectName SDK utility: prepare_headers

defmodule ProjectName.PrepareHeaders do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, Media, Param, Utility}
  alias ProjectName.Option, as: O

  @spec prepare_headers_impl(Utility.vmap()) :: Utility.vmap()
  def prepare_headers_impl(ctx) do
    out = S.clone(O.option(ctx, O.entry("headers")))
    out = if S.ismap(out), do: out, else: S.jm([])

    # A call's own headers replace the client's of the same name, whatever its case.
    call = S.getpath(ctx, "ctrl.headers")

    if S.ismap(call) do
      Clean.clean_add_sensitive(ctx, call)

      Enum.each(H.entries(call), fn {name, val} ->
        drop_headers(out, [String.downcase(to_string(name))])
        if val != nil, do: S.setprop(out, name, val)
      end)
    end

    out = Media.media_headers(S.getprop(ctx, "point"), out)

    # A header argument replaces a default of the same name, whatever its case.
    Enum.each(Param.call_args(ctx, "header"), fn {_name, wire, val} ->
      if val != nil do
        key = String.downcase(wire)
        drop_headers(out, [key])
        S.setprop(out, key, S.stringify(val))
      end
    end)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a cookie of the same name among those the
    # caller's headers already send.
    sent = Enum.filter(Param.call_args(ctx, "cookie"), fn {_name, _wire, val} -> val != nil end)

    if sent != [] do
      names =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          if S.ismap(val), do: Enum.map(S.keysof(val), &S.escurl/1), else: [wire]
        end)

      given =
        Enum.filter(H.entries(out), fn {k, _} -> is_binary(k) and String.downcase(k) == "cookie" end)

      kept = Enum.flat_map(given, fn {_, v} -> if is_binary(v), do: cookie_keep(v, names), else: [] end)

      Enum.each(given, fn {k, _} -> S.delprop(out, k) end)

      pairs =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          case cookie_pair(wire, val) do
            "" -> []
            pair -> [pair]
          end
        end)

      if kept ++ pairs != [], do: S.setprop(out, "cookie", Enum.join(kept ++ pairs, "; "))
    end

    out
  end

  # Removes the headers of these lower-case names, whatever their own case.
  @spec drop_headers(term(), [binary()]) :: :ok
  def drop_headers(headers, names) do
    for key <- S.keysof(headers), String.downcase(key) in names, do: S.delprop(headers, key)
    :ok
  end

  # The control of a direct call, with the headers it passes beside it over the control's own.
  @spec direct_ctrl(term()) :: Utility.vmap()
  def direct_ctrl(fetchargs) do
    ctrl = copied(S.getprop(fetchargs, "ctrl"))
    own = S.getprop(fetchargs, "headers")

    if S.ismap(own) do
      headers = copied(S.getprop(ctrl, "headers"))
      drop_headers(headers, Enum.map(S.keysof(own), &String.downcase/1))
      Enum.each(H.entries(own), fn {key, val} -> S.setprop(headers, key, val) end)
      S.setprop(ctrl, "headers", headers)
    end

    ctrl
  end

  defp copied(given) do
    out = S.jm([])
    if S.ismap(given), do: Enum.each(H.entries(given), fn {key, val} -> S.setprop(out, key, val) end)
    out
  end

  # The lower-case names of the headers a call passes itself.
  @spec own_headers(Utility.vmap()) :: [binary()]
  def own_headers(ctx) do
    args = for {_name, wire, val} <- Param.call_args(ctx, "header"), val != nil, do: wire
    call = H.to_map(S.getpath(ctx, "ctrl.headers"))
    given = for {key, val} <- H.entries(call), val != nil, do: key
    Enum.map(args ++ given, &String.downcase/1)
  end

  # The schemes of each set the API declares, in order.
  defp set_schemes(ctx) do
    for {_i, set} <- H.entries(S.getpath(ctx, "config.sets")), do: O.schemes(set)
  end

  # The schemes of the API's first set.
  @spec first_schemes(Utility.vmap()) :: [term()]
  def first_schemes(ctx), do: List.first(set_schemes(ctx), [])

  # The lower-case names of the headers the schemes send a credential in.
  @spec scheme_headers(Utility.vmap(), [term()], boolean()) :: [binary()]
  def scheme_headers(ctx, schemes, lone) do
    asked = if lone, do: O.option(ctx, O.entry("auth.name"))

    names =
      Enum.flat_map(schemes, fn scheme ->
        cond do
          S.getprop(scheme, "kind") == "hmac" -> [O.walk(scheme, "hmac.header")]
          H.str_or(O.walk(scheme, "auth.in"), "header") == "header" -> [O.walk(scheme, "auth.name"), asked]
          true -> []
        end
      end)

    for name <- names, is_binary(name) and name != "", do: String.downcase(name)
  end

  # Whether one of these header names is one the scheme sends its credential in.
  @spec carries?(Utility.vmap(), term(), boolean(), [binary()]) :: boolean()
  def carries?(ctx, scheme, lone, held),
    do: Enum.any?(scheme_headers(ctx, [scheme], lone), &(&1 in held))

  # Beside a credential of the client's, a caller's header under a scheme's
  # name stays only where the call passes it or its scheme lacks a credential.
  @spec drop_caller_headers(Utility.vmap(), term(), [binary()], [term()]) :: :ok
  def drop_caller_headers(ctx, headers, own, lacking) do
    schemes = O.schemes(O.declared_set(ctx))
    lone = length(schemes) == 1
    kept = own ++ scheme_headers(ctx, lacking, lone)
    names = scheme_headers(ctx, first_schemes(ctx), false) ++ scheme_headers(ctx, schemes, lone)
    drop_headers(headers, Enum.reject(names, &(&1 in kept)))
  end

  # A redirect to another origin drops only the headers the registry knows.
  @spec register_headers(Utility.vmap()) :: :ok
  def register_headers(ctx) do
    schemes = O.schemes(O.declared_set(ctx))

    names =
      scheme_headers(ctx, schemes, length(schemes) == 1) ++
        Enum.flat_map(set_schemes(ctx), &scheme_headers(ctx, &1, false))

    for {key, val} <- H.entries(S.getpath(ctx, "spec.headers")),
        val != nil and String.downcase(key) in names,
        do: Utility.clean_add(ctx, S.stringify(val))

    :ok
  end

  # The caller's cookie pieces with the named cookies removed: a cookie is one
  # ;-delimited piece, whatever its value holds.
  @spec cookie_keep(binary(), [binary()]) :: [binary()]
  def cookie_keep(header, names) do
    header
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(fn cookie -> cookie == "" or cookie_name(cookie) in names end)
  end

  defp cookie_name(cookie), do: cookie |> String.split("=", parts: 2) |> hd() |> String.trim()

  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  defp cookie_pair(wire, val) do
    esc = fn v -> S.escurl(S.stringify(v)) end

    pairs =
      cond do
        S.islist(val) ->
          Enum.map(H.entries(val), fn {_i, item} -> wire <> "=" <> esc.(item) end)

        S.ismap(val) ->
          Enum.map(S.keysof(val), fn k -> S.escurl(k) <> "=" <> esc.(S.getprop(val, k)) end)

        true ->
          [wire <> "=" <> esc.(val)]
      end

    Enum.join(pairs, "; ")
  end
end
