# ProjectName SDK utility: origin
#
# The API's origins, and the bare request sent to any other.

defmodule ProjectName.Origin.Bare do
  # A bare request as built, its method upper-cased and its headers as sent. A
  # struct outside the heap, which nothing that holds it can change.
  defstruct [:url, :method, headers: %{}]
end

defmodule ProjectName.Origin do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Plain, Utility}
  alias ProjectName.Option, as: O
  alias ProjectName.Origin.Bare

  # An http or https URL's origin, a scheme's own port left out: empty for any
  # other text, and for a host or port that a transport could read another way.
  @spec origin_of(term()) :: binary()
  def origin_of(url) when is_binary(url) do
    with [_, scheme, server] <- Regex.run(~r/\A(https?):\/\/([^\/?#]*)/i, url),
         false <- server =~ ~r/[\x00-\x20\x7F\\]/,
         # What follows the first "@" where the text names a user.
         named = server |> String.split("@", parts: 2) |> List.last(),
         [_, host, port] <-
           Regex.run(~r/\A([A-Za-z0-9._~\x80-\xFF-]+|\[[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*\])((?::[0-9]*)?)\z/, named),
         {:ok, shown} <- shown_port(String.downcase(scheme, :ascii), String.trim_leading(port, ":")) do
      String.downcase(scheme <> "://" <> host, :ascii) <> shown
    else
      _ -> ""
    end
  end

  def origin_of(_url), do: ""

  defp shown_port(_scheme, ""), do: {:ok, ""}

  defp shown_port(scheme, digits) do
    case {scheme, String.to_integer(digits)} do
      {"http", 80} -> {:ok, ""}
      {"https", 443} -> {:ok, ""}
      {_, port} when port <= 65535 -> {:ok, ":" <> Integer.to_string(port)}
      _ -> :error
    end
  end

  # The origins a link declares for itself; the model's bn.link.origins.
  @spec link_origins(term()) :: [term()]
  def link_origins(link), do: H.elements(H.get_ctx_prop(link, "origins"))

  # A point's server as the client reaches it, with the names left without a
  # value: each variable at the caller's value by its name, else its default,
  # else, in test mode, a stand-in.
  @spec server_url(Utility.vmap() | nil, term()) :: {binary(), [binary()]}
  def server_url(ctx, server) do
    given =
      case O.option(ctx, O.derived("server")) do
        %{"variable" => held} -> held
        _ -> %{}
      end

    defaults = O.texts(H.get_ctx_prop(server, "variables"))
    testmode = O.option(ctx, O.derived("testmode")) == true

    value = fn name ->
      Enum.find([Map.get(given, name), Map.get(defaults, name), if(testmode, do: "test-" <> name)], &(&1 not in [nil, ""]))
    end

    declared = declared_url(server)
    missing = for [_, name] <- Regex.scan(~r/\{([^{}]+)\}/, declared), value.(name) == nil, do: name
    url = Regex.replace(~r/\{([^{}]+)\}/, declared, fn whole, name -> value.(name) || whole end)

    # A variable that opens the URL stands for its origin, as apidef reads it.
    opened =
      declared =~ ~r/\A\{[^{}]+\}(\z|[\/?#])/ and not (url =~ ~r/\A([a-z][a-z0-9+.-]*:)?\/\//i) and
        not String.starts_with?(url, "/")

    url = if missing == [] and opened, do: "https://" <> url, else: url
    base = H.strv(O.option(ctx, O.entry("base")))
    relative = url != "" and base != "" and not (url =~ ~r/\A[a-z][a-z0-9+.-]*:/i)
    {if(missing == [] and relative, do: resolve(base, url) || url, else: url), missing}
  end

  # A server's URL as declared, before its variables are filled.
  @spec declared_url(term()) :: binary()
  def declared_url(server),
    do: H.str_or(H.get_ctx_prop(server, "template"), H.strv(H.get_ctx_prop(server, "url")))

  # A reference read against a URL, or nil where it is none.
  @spec resolve(binary(), binary()) :: binary() | nil
  def resolve(url, reference) do
    URI.to_string(URI.merge(url, reference))
  rescue
    _ -> nil
  end

  # The API's origins: the client's base, a server the point declares, an
  # origin the link declares, and, without a base, a direct/2 call's URL. A
  # server with a variable left names none.
  @spec api_origin?(Utility.vmap() | nil, term(), term()) :: boolean()
  def api_origin?(ctx, url, link \\ nil) do
    origin = origin_of(url)

    origin != "" and
      Enum.any?(declared(ctx) ++ link_origins(link), fn one ->
        is_binary(one) and not (one =~ ~r/[{}]/) and origin_of(one) == origin
      end)
  end

  defp declared(ctx) do
    base = H.strv(O.option(ctx, O.entry("base")))
    direct = H.get_ctx_prop(H.get_ctx_prop(ctx, "out"), "direct")
    point = H.get_ctx_prop(ctx, "point")

    servers =
      for server <- H.elements(H.get_ctx_prop(point, "servers")), {url, []} <- [server_url(ctx, server)], do: url

    [if(base == "", do: H.get_ctx_prop(direct, "path"), else: base) | servers]
  end

  # A bare request's "bare" key holds its URL, method and headers as built,
  # and bare_request records the same on its call, so a wrapper that rebuilds
  # the definition does not lose it. No wrapper signs it or adds to it, and it
  # is refused unless all three still read as built.
  @spec mark_bare(binary(), Utility.vmap()) :: Utility.vmap()
  def mark_bare(url, fetchdef) do
    headers = header_record(S.getprop(fetchdef, "headers")) || %{}
    S.setprop(fetchdef, "bare", %Bare{url: url, method: method_of(fetchdef), headers: headers})
    fetchdef
  end

  @spec bare?(term()) :: boolean()
  def bare?(fetchdef), do: is_struct(H.get_ctx_prop(fetchdef, "bare"), Bare)

  # The client's own tls trust judges the API's origins, and where a request
  # that is not bare began, as its credentials went there.
  @spec trust_holds?(Utility.vmap() | nil, binary(), binary(), term()) :: boolean()
  def trust_holds?(ctx, url, first, fetchdef),
    do: (not bare?(fetchdef) and origin_of(first) == origin_of(url)) or api_origin?(ctx, url)

  # The bare requests a call has on its way, the newest last.
  @spec bare_calls(Utility.vmap() | nil) :: [struct()]
  def bare_calls(ctx) do
    calls = H.get_ctx_prop(H.get_ctx_prop(ctx, "out"), "bare")
    if is_list(calls), do: calls, else: []
  end

  # The record of a bare request: its definition's, else its call's for the URL.
  # While a call has one on its way, a request to neither its URL nor one of the
  # API's origins is that request with its URL changed.
  @spec bare_of(Utility.vmap() | nil, term(), term()) :: struct() | nil
  def bare_of(ctx, url, fetchdef) do
    calls = bare_calls(ctx)

    cond do
      bare?(fetchdef) -> S.getprop(fetchdef, "bare")
      calls == [] -> nil
      held = Enum.find(calls, &(&1.url == url)) -> held
      api_origin?(ctx, url) -> nil
      true -> List.last(calls)
    end
  end

  defp method_of(fetchdef),
    do: fetchdef |> S.getprop("method") |> to_string() |> H.str_or("GET") |> String.upcase(:ascii)

  # As the transport reads headers: a map node alone, a nil value left unsent,
  # any other as the text that goes out, the spellings of a name joined. Nil
  # where it can read none.
  defp header_record(headers) do
    cond do
      S.ismap(headers) ->
        for {name, value} <- H.entries(headers), value != nil, reduce: %{} do
          held ->
            text = String.trim(Plain.header_text(name, value))
            Map.update(held, String.downcase(name, :ascii), text, &(&1 <> ", " <> text))
        end

      H.truthy(headers) ->
        nil

      true ->
        %{}
    end
  end

  @spec bare_refusal(Utility.vmap(), term(), Utility.vmap(), struct()) :: Utility.sdk_error() | nil
  def bare_refusal(ctx, url, fetchdef, built) do
    refuse = &Context.make_error(ctx, "binary_link_refused", "a request to another origin " <> &1)
    now = header_record(S.getprop(fetchdef, "headers"))

    cond do
      url != built.url ->
        refuse.("had its URL changed after it was built")

      method_of(fetchdef) != built.method ->
        refuse.("had its method changed after it was built")

      now == nil ->
        refuse.("carries headers that cannot be read")

      now != built.headers ->
        names = Map.keys(Map.merge(built.headers, now))
        differ = Enum.filter(Enum.sort(names), &(Map.get(built.headers, &1) != Map.get(now, &1)))
        refuse.("had its headers changed after it was built: " <> Enum.join(differ, ", "))

      true ->
        nil
    end
  end

  # A bare request as sent, with its own headers and none of a caller's
  # transport's credentials, else refused; any other request as it is.
  @spec bare_checked(Utility.vmap(), term(), Utility.vmap()) :: Utility.pair(Utility.vmap())
  def bare_checked(ctx, url, fetchdef) do
    bare = bare_of(ctx, url, fetchdef)
    refused = if bare != nil, do: bare_refusal(ctx, url, fetchdef, bare)

    cond do
      bare == nil ->
        {fetchdef, nil}

      refused != nil ->
        {nil, refused}

      true ->
        sent = H.without(fetchdef, "headers")
        S.setprop(sent, "headers", H.deep(bare.headers))
        S.setprop(sent, "credentials", "omit")
        S.setprop(sent, "bare", bare)
        {sent, nil}
    end
  end

  # The check in front of the transport the client installed: its own, the test
  # feature's mock or a caller's fetcher.
  @spec bare_guard(function()) :: function()
  def bare_guard(inner) do
    fn ctx, url, fetchdef ->
      case bare_checked(ctx, url, fetchdef) do
        {nil, refused} -> {nil, refused}
        {checked, _} -> inner.(ctx, url, checked)
      end
    end
  end
end
