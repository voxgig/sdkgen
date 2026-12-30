# ProjectName SDK utility: prepare_headers

defmodule ProjectName.PrepareHeaders do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, MakeUrl, Media, Param, Plain, Utility}
  alias ProjectName.Option, as: O

  @spec prepare_headers_impl(Utility.vmap()) :: Utility.vmap()
  def prepare_headers_impl(ctx) do
    out = S.clone(O.option(ctx, O.entry("headers")))
    out = if S.ismap(out), do: out, else: S.jm([])

    # A call's own headers replace the client's of the same name, whatever its case.
    call = own_headers(ctx)

    if call != nil do
      Clean.clean_add_sensitive(ctx, call)

      Enum.each(H.entries(call), fn {name, val} ->
        drop_headers(out, [String.downcase(to_string(name))])
        if val != nil, do: S.setprop(out, name, val)
      end)
    end

    out = Media.media_headers(S.getprop(ctx, "point"), out)

    # A header argument replaces a default of the same name, whatever its case.
    Enum.each(carried_args(ctx, "header"), fn {_name, wire, val} ->
      key = String.downcase(wire)
      drop_headers(out, [key])
      S.setprop(out, key, Plain.header_text(key, val))
    end)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a same-named cookie the caller's headers send.
    args = carried_args(ctx, "cookie")

    names =
      Enum.flat_map(args, fn {_name, wire, val} ->
        if S.ismap(val), do: Enum.map(S.keysof(val), &S.escurl/1), else: [wire]
      end)

    pairs = for {_name, wire, val} <- args, pair = cookie_pair(wire, val), pair != "", do: pair

    # One cookie header goes out, however often the caller spells its name.
    spelled = Enum.count(S.keysof(out), &(String.downcase(&1) == "cookie"))
    if args != [] or spelled > 1, do: set_cookies(out, sent_cookies(out, names) ++ pairs)

    out
  end

  # The headers a call passes, each value as the text that goes out.
  defp own_headers(ctx), do: Plain.header_map(S.getpath(ctx, "ctrl.headers"))

  # The arguments a call gives in its headers or cookies, each as {name, wire,
  # val}. One that the entity's match holds gives way to the call's own headers.
  @spec carried_args(Utility.vmap(), binary()) :: [{binary(), binary(), term()}]
  def carried_args(ctx, kind) do
    headers = own_headers(ctx)
    own = Enum.map(S.keysof(headers), &placed("header", &1)) ++ cookie_names(sent_cookies(headers, []))

    for {name, wire, val, held} <- Param.call_args(ctx, kind),
        val != nil and not (held and placed(kind, wire) in own),
        do: {name, wire, val}
  end

  # The cookies these headers send, however the header is spelled, less the named ones.
  @spec sent_cookies(term(), [binary()]) :: [binary()]
  def sent_cookies(headers, names) do
    for {key, val} <- H.entries(headers),
        is_binary(val) and String.downcase(key) == "cookie",
        cookie <- cookie_keep(val, names),
        do: cookie
  end

  @spec set_cookies(term(), [binary()]) :: :ok
  def set_cookies(headers, cookies) do
    drop_headers(headers, ["cookie"])
    if cookies != [], do: S.setprop(headers, "cookie", Enum.join(cookies, "; "))
    :ok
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
    ctrl = copied(Plain.named(S.getprop(fetchargs, "ctrl")))
    own = Plain.header_map(S.getprop(fetchargs, "headers"))

    if own != nil do
      headers = copied(Plain.header_map(S.getprop(ctrl, "headers")))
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

  # A name after the place it is sent in. A header's has no case; a cookie's
  # and a query parameter's have one.
  @spec placed(binary(), binary()) :: binary()
  def placed("header", name), do: "header:" <> String.downcase(name)
  def placed(where, name), do: where <> ":" <> name

  defp parted(pair) do
    [name | rest] = String.split(pair, "=", parts: 2)
    {String.trim(name), rest |> List.first("") |> String.trim()}
  end

  defp unescaped(text) do
    decoded = URI.decode(text)
    if String.valid?(decoded), do: decoded, else: text
  rescue
    ArgumentError -> text
  end

  # The names, decoded, and the values of the query a path holds.
  defp path_query(path) when is_binary(path) do
    {_route, query, _fragment} = MakeUrl.part_url(path)

    for pair <- query |> String.replace_prefix("?", "") |> String.split("&"), pair != "" do
      {name, val} = parted(pair)
      {unescaped(name), val}
    end
  end

  defp path_query(_path), do: []

  defp cookie_names(cookies), do: Enum.map(cookies, &placed("cookie", elem(parted(&1), 0)))

  defp names_in(headers, query, path) do
    given = fn bag -> for {key, val} <- H.entries(bag), val != nil, do: key end
    asked = given.(query) ++ Enum.map(path_query(path), &elem(&1, 0))

    Enum.map(given.(headers), &placed("header", &1)) ++
      cookie_names(sent_cookies(headers, [])) ++ Enum.map(asked, &placed("query", &1))
  end

  # The names a call passes itself: in its headers, in the header and cookie
  # arguments its operation declares, and in the query of a direct call or of
  # the path. A query argument gives way to the client's credential: the types
  # name it, so a call may pass a placeholder there.
  @spec own_names(Utility.vmap()) :: [binary()]
  def own_names(ctx) do
    point = S.getprop(ctx, "point")
    direct = S.getprop(S.getprop(ctx, "out"), "direct")

    cookies =
      Enum.flat_map(carried_args(ctx, "cookie"), fn {_name, wire, val} -> cookie_keep(cookie_pair(wire, val), []) end)

    Enum.map(carried_args(ctx, "header"), fn {_name, wire, _val} -> placed("header", wire) end) ++
      cookie_names(cookies) ++
      names_in(own_headers(ctx), S.getprop(direct, "query"),
        S.getprop(direct, "path") || S.getprop(point, "orig"))
  end

  # The names what the request carries is sent under.
  @spec sent_names(Utility.vmap()) :: [binary()]
  def sent_names(ctx) do
    spec = S.getprop(ctx, "spec")
    names_in(S.getprop(spec, "headers"), S.getprop(spec, "query"), S.getprop(spec, "path"))
  end

  # The sets the API declares, in order.
  @spec config_sets(Utility.vmap()) :: [term()]
  def config_sets(ctx), do: Enum.map(H.entries(S.getpath(ctx, "config.sets")), &elem(&1, 1))

  # The names the schemes send a credential under, a lone one's as the client renames it too.
  @spec scheme_names(Utility.vmap(), [term()], boolean()) :: [binary()]
  def scheme_names(ctx, schemes, lone) do
    asked = if lone, do: O.option(ctx, O.entry("auth.name"))

    names =
      Enum.flat_map(schemes, fn scheme ->
        if S.getprop(scheme, "kind") == "hmac" do
          [{"header", O.walk(scheme, "hmac.header")}]
        else
          where = H.str_or(O.walk(scheme, "auth.in"), "header")
          [{where, O.walk(scheme, "auth.name")}, {where, asked}]
        end
      end)

    for {where, name} <- names, is_binary(name) and name != "", do: placed(where, name)
  end

  # The names these sets and the client's own send a credential under.
  @spec credential_names(Utility.vmap(), [term()]) :: [binary()]
  def credential_names(ctx, sets) do
    schemes = O.schemes(O.declared_set(ctx))

    scheme_names(ctx, Enum.flat_map(sets, &O.schemes/1), false) ++
      scheme_names(ctx, schemes, length(schemes) == 1)
  end

  # Whether one of these names is one the scheme sends under.
  @spec carries?(Utility.vmap(), term(), boolean(), [binary()]) :: boolean()
  def carries?(ctx, scheme, lone, held),
    do: Enum.any?(scheme_names(ctx, [scheme], lone), &(&1 in held))

  # Beside a credential of the client's, what the caller set under a scheme's
  # name stays only where the call passes it or its scheme lacks a credential.
  # Takes the rest out of the headers, and returns the query parameters that go.
  @spec drop_caller(Utility.vmap(), term(), [binary()], [term()]) :: [binary()]
  def drop_caller(ctx, headers, own, lacking) do
    kept = own ++ scheme_names(ctx, lacking, length(O.schemes(O.declared_set(ctx))) == 1)
    gone = Enum.reject(credential_names(ctx, Enum.take(config_sets(ctx), 1)), &(&1 in kept))

    sent_in = fn where ->
      for name <- gone, String.starts_with?(name, where), do: String.replace_prefix(name, where, "")
    end

    drop_headers(headers, sent_in.("header:"))
    cookies = sent_cookies(headers, sent_in.("cookie:"))
    if length(cookies) < length(sent_cookies(headers, [])), do: set_cookies(headers, cookies)
    sent_in.("query:")
  end

  # A value the caller sends under a scheme's name is a credential: a redirect
  # to another origin and a cleaned copy drop only what the registry knows. A
  # parameter the call does not pass itself may yet give way to what the secrets
  # feature resolves, so that feature registers those it leaves.
  @spec register_caller(Utility.vmap(), [binary()]) :: :ok
  def register_caller(ctx, own) do
    spec = S.getprop(ctx, "spec")
    headers = S.getprop(spec, "headers")
    names = credential_names(ctx, config_sets(ctx))
    resolves = O.feature_option(ctx, "secrets", "active") == true

    for {key, val} <- H.entries(headers), do: register_named(ctx, names, "header", key, [val])

    for {name, val} <- Enum.map(sent_cookies(headers, []), &parted/1),
        do: register_named(ctx, names, "cookie", name, [val, unescaped(val)])

    for {key, val} <- H.entries(S.getprop(spec, "query")),
        !resolves or placed("query", key) in own,
        do: register_named(ctx, names, "query", key, [val])

    register_query(ctx, S.getprop(spec, "path"), S.getprop(spec, "params"))
  end

  # Registers what the query of a URL or a path carries under a scheme's name.
  @spec register_query(Utility.vmap(), binary() | nil, Utility.vmap() | nil) :: :ok
  def register_query(ctx, url, params \\ nil) do
    names = credential_names(ctx, config_sets(ctx))

    for {name, val} <- path_query(url) do
      case Regex.run(~r/^\{(.*)\}$/, val) do
        [_, param] -> register_named(ctx, names, "query", name, [S.getprop(params, param)])
        nil -> register_named(ctx, names, "query", name, [val, unescaped(val)])
      end
    end

    :ok
  end

  defp register_named(ctx, names, where, name, vals) do
    if placed(where, name) in names do
      for val <- vals, val != nil, do: Utility.clean_add(ctx, Plain.wire_text(val))
    end
  end

  # The caller's cookie pieces with the named cookies removed: a cookie is one
  # ;-delimited piece, whatever its value holds.
  defp cookie_keep(header, names) do
    header
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(fn cookie -> cookie == "" or elem(parted(cookie), 0) in names end)
  end

  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  defp cookie_pair(wire, val) do
    esc = fn v -> S.escurl(Plain.wire_text(v)) end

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
