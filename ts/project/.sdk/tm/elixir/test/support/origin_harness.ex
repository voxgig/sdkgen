# ProjectName SDK origin test harness
#
# The API, another server beside it, and a client whose features and transport
# a test chooses. Both servers listen on the loopback interface, so a case sees
# what the SDK's own transport sends. 127.0.0.1 and localhost differ as hosts,
# so as origins.

defmodule ProjectName.OriginHarness do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Features, Fetcher, Omni, Origin, Utility}
  alias ProjectName.Option, as: O

  @key "APIKEY-canary-k4f8w2"
  @bearer "BEARER-canary-b7d2x5"
  @refresh "REFRESH-canary-r3n6y8"
  @refreshed "REFRESHED-canary-t9q1z4"
  @opt "OPTION-canary-o5h3j7"
  @cookie "COOKIE-canary-c2m8l6"
  @secret "HMAC-secret-s6v4p9"

  @capsig "CAPSIG-p9o8i7u6y5"
  @capkey "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
  @captoken "captok-7"

  # As a store signs a download, plain values beside the secret ones.
  @signed "/file?X-Amz-Algorithm=HMAC-SHA256" <>
            "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600" <>
            "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7&X-Amz-Signature=CAPSIG-p9o8i7u6y5" <>
            "&response-content-type=application%2Foctet-stream" <>
            "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

  def bearer, do: @bearer
  def refreshed, do: @refreshed
  def opt, do: @opt
  def cookie, do: @cookie
  def capability, do: [@capsig, @capkey, @captoken]

  # A test in a struct scope, which frees every client the test builds.
  defmacro scoped(name, do: body) do
    quote do
      test unquote(name) do
        S.scope(fn ->
          unquote(body)
          :ok
        end)
      end
    end
  end

  # ---- the servers -----------------------------------------------------------

  # Both servers, for as long as the calling process lives.
  def open do
    {api, port} = listening()
    {other, beside} = listening()

    world = %{
      api: "http://127.0.0.1:#{port}",
      # The other server, at the address an operation may declare, and under a
      # name that nothing declares.
      declared: "http://127.0.0.1:#{beside}",
      otherhost: "http://localhost:#{beside}"
    }

    {:ok, _} = Agent.start_link(fn -> world end, name: __MODULE__)
    fresh()
    spawn_link(fn -> serve(api, :api) end)
    spawn_link(fn -> serve(other, :other) end)
    :ok
  end

  # The servers as a case finds them.
  def fresh,
    do: Agent.update(__MODULE__, &Map.merge(&1, %{moved: nil, spent: false, signatures: [], arrivals: []}))

  # Forgets what arrived.
  def reset, do: Agent.update(__MODULE__, &%{&1 | arrivals: []})

  # Where the API redirects a request for any other path of its own.
  def redirect_to(url), do: Agent.update(__MODULE__, &%{&1 | moved: url})

  def api, do: world(:api)
  def declared, do: world(:declared)
  def otherhost, do: world(:otherhost)
  def landed, do: declared() <> "/landed"
  def signed, do: otherhost() <> @signed

  # What arrived at a server, or at both, in order.
  def arrivals(at \\ nil), do: Enum.filter(world(:arrivals), &(at in [nil, &1.at]))

  def refreshes, do: Enum.count(arrivals(:api), &(&1.url == "/token"))

  defp world(name), do: Agent.get(__MODULE__, &Map.get(&1, name))

  defp listening do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :http_bin, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    {listen, port}
  end

  defp serve(listen, at) do
    with {:ok, sock} <- :gen_tcp.accept(listen) do
      sent = received(sock, at)
      {status, headers, body} = Agent.get_and_update(__MODULE__, &answered(&1, sent))

      lines =
        for {name, value} <- [{"content-type", "application/json"}, {"connection", "close"} | headers],
            do: "#{name}: #{value}\r\n"

      :gen_tcp.send(sock, [
        "HTTP/1.1 #{status} Answer\r\ncontent-length: #{byte_size(body)}\r\n", lines, "\r\n",
        if(sent.method == "HEAD", do: "", else: body)
      ])

      :gen_tcp.close(sock)
      serve(listen, at)
    end
  end

  # A request read to its end, a repeated header's values joined.
  defp received(sock, at) do
    {:ok, {:http_request, method, {:abs_path, url}, _}} = :gen_tcp.recv(sock, 0, 5000)
    headers = headers(sock, %{})
    :ok = :inet.setopts(sock, packet: :raw)
    size = String.to_integer(Map.get(headers, "content-length", "0"))
    body = if headers["transfer-encoding"] == "chunked", do: chunks(sock), else: exactly(sock, size)

    %{at: at, origin: "http://" <> headers["host"], method: to_string(method), url: url, headers: headers, body: body}
  end

  defp headers(sock, held) do
    case :gen_tcp.recv(sock, 0, 5000) do
      {:ok, {:http_header, _, name, _, value}} ->
        headers(sock, Map.update(held, String.downcase(to_string(name), :ascii), value, &(&1 <> ", " <> value)))

      {:ok, :http_eoh} ->
        held
    end
  end

  defp exactly(_sock, 0), do: ""

  defp exactly(sock, size) do
    {:ok, data} = :gen_tcp.recv(sock, size, 5000)
    data
  end

  defp chunks(sock) do
    :ok = :inet.setopts(sock, packet: :line)
    {:ok, line} = :gen_tcp.recv(sock, 0, 5000)
    :ok = :inet.setopts(sock, packet: :raw)
    size = line |> String.trim() |> String.to_integer(16)
    data = binary_part(exactly(sock, size + 2), 0, size)
    if size == 0, do: "", else: data <> chunks(sock)
  end

  # A request is in the list before its answer goes out.
  defp answered(world, sent) do
    path = hd(String.split(sent.url, "?"))
    api = sent.at == :api
    signature = if api, do: sent.headers["x-hmac"]

    {if(api, do: api_reply(path, sent, world), else: other_reply(path, world)),
     %{
       world
       | spent: world.spent or (api and path == "/guarded"),
         signatures: List.wrap(signature) ++ world.signatures,
         arrivals: world.arrivals ++ [sent]
     }}
  end

  defp ok_reply, do: {200, [], ~s({"ok":true})}
  defp empty_reply(status), do: {status, [], "{}"}
  defp moved_to(status, url), do: {status, [{"location", url}], ""}

  defp api_reply("/token", _, _), do: {200, [], ~s({"access_token":"#{@refreshed}"})}

  # The token a client holds before its first call there is spent.
  defp api_reply("/guarded", sent, world),
    do: if(world.spent and holds?(sent, @refreshed), do: ok_reply(), else: empty_reply(403))

  defp api_reply("/up", _, world), do: moved_to(307, world.declared <> "/landed")
  defp api_reply("/up-other", _, world), do: moved_to(307, world.otherhost <> "/landed")
  defp api_reply("/away-back", _, world), do: moved_to(307, world.otherhost <> "/back")
  defp api_reply("/signed", _, world), do: moved_to(302, world.otherhost <> @signed)
  defp api_reply("/created", _, world), do: {201, [{"location", world.otherhost <> @signed}], ~s({"id":"c1"})}
  defp api_reply(path, _, world) when path in ["/home", "/ok"] or world.moved == nil, do: ok_reply()
  defp api_reply(_, _, world), do: moved_to(307, world.moved)

  defp other_reply("/denied", _), do: empty_reply(403)
  defp other_reply("/unauthorized", _), do: empty_reply(401)
  defp other_reply("/hop", world), do: moved_to(302, world.otherhost <> "/landed")
  defp other_reply("/hop-same", _), do: moved_to(302, "/landed")
  defp other_reply("/back", world), do: moved_to(307, world.api <> "/home")
  defp other_reply(_, _), do: {200, [{"x-cost", "5"}], ~s({"id":"landed","title":"Landed"})}

  # ---- what a request carried ------------------------------------------------

  def header_holds?(arrival, text), do: Enum.any?(Map.values(arrival.headers), &String.contains?(&1, text))

  def holds?(arrival, text), do: String.contains?(arrival.url, text) or header_holds?(arrival, text)

  # Every canary a request to another origin must not carry, wherever it hides.
  def leaked(arrival) do
    values = [@key, @bearer, @refresh, @refreshed, @opt, @cookie, @secret | world(:signatures)]

    for(one <- values, holds?(arrival, one) or String.contains?(arrival.body, one), do: one) ++
      for name <- ["authorization", "cookie", "x-api-key", "x-hmac"], arrival.headers[name] != nil, do: name
  end

  # ---- the client ------------------------------------------------------------

  # The options that hold the signing key here: every SDK has them, and nothing
  # these cases send reads them.
  @key_id "path.prefix"
  @key_secret "path.suffix"

  # PayConex's format, signing into a header of its own.
  def hmac_scheme do
    %{
      "name" => "hmac",
      "kind" => "hmac",
      "slot" => %{"id" => @key_id, "secret" => @key_secret},
      "credential" => [@key_id, @key_secret],
      "hmac" => %{
        "header" => "x-hmac",
        "value" => ["Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp",
                    "\", response=\"", "signature", "\""],
        "sign" => ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""],
        "digest" => "sha256",
        "decode" => "utf8",
        "output" => "hex",
        "body" => %{"digest" => "sha256", "output" => "hex"},
        "nonce" => %{"bytes" => 32, "output" => "hex"},
        "time" => "unix",
        "path" => "path"
      }
    }
  end

  # The scheme a refreshed token goes to, beside the one that signs.
  def bearer_scheme do
    %{
      "name" => "bearer",
      "kind" => "bearer",
      "slot" => %{"token" => "token"},
      "credential" => ["token"],
      "auth" => %{"in" => "header", "name" => "Authorization", "prefix" => "Bearer"}
    }
  end

  # The secrets feature's options, whose chain reads the signing key off the
  # client's, exchanging its refresh token on these statuses.
  def refreshing(statuses) do
    %{"exchange" => %{"active" => true, "url" => api() <> "/token", "statuses" => statuses, "refresh" => @refresh}}
  end

  # What the pipeline gives an API request before the transport.
  def api_headers do
    S.jm(["authorization", "Bearer " <> @bearer, "x-api-key", @key, "x-opt", @opt, "cookie", "origin-probe=" <> @cookie])
  end

  # A copy of a map with one value of its own.
  def with_value(node, key, value), do: S.setprop(H.without(node, key), key, value)

  # A map with the value at these keys changed, a copy along the path: every
  # client shares the config the SDK generates.
  def changed(node, [], change), do: change.(node)
  def changed(node, [key | keys], change), do: with_value(node, key, changed(S.getprop(node, key), keys, change))

  # A client of these options, each where this SDK sets it.
  def made(options), do: ProjectName.new(Omni.at_path(options))

  # A client as the generated constructor leaves it: the options, the clean
  # registry, the check of a bare request in front of the transport, and the
  # features' wrappers over it, in the order given. Its schemes are the case's,
  # which this SDK need not declare. `opts`: transport:, wrap:, schemes:.
  def stack(features \\ [], opts \\ []) do
    given = fn ->
      S.jm(["base", api(), "headers", S.jm(["x-opt", @opt, "cookie", "origin-probe=" <> @cookie]), "auth", Omni.auth_off()])
    end

    client = made(given.())
    utility = ProjectName.get_utility(client)
    own = ProjectName.get_root_ctx(client)

    options = Omni.at_path(given.())
    S.setpath(options, O.path("auth.active"), true)
    S.setpath(options, O.path(@key_id), @key)
    S.setpath(options, O.path(@key_secret), @secret)

    defaults = S.clone(S.getprop(S.getprop(own, "config"), "options"))
    S.setpath(defaults, O.path("auth"), S.jm(["active", true]))
    set = %{"name" => "origin", "scheme" => Keyword.get(opts, :schemes, [hmac_scheme()])}

    config =
      S.getprop(own, "config")
      |> with_value("options", defaults)
      |> with_value("sets", H.deep([set]))

    rootctx =
      Context.new(
        S.jm([
          "client", client,
          "utility", utility,
          "config", config,
          "options", options,
          "shared", S.jm([]),
          "cleancfg", S.getprop(own, "cleancfg")
        ])
      )

    S.setprop(client, "features", [])
    S.setprop(client, "_signer", nil)
    S.setprop(client, "_rootctx", rootctx)
    Enum.each([@key, @secret, "origin-probe=" <> @cookie], &Utility.clean_add(rootctx, &1))
    S.setprop(utility, "fetcher", Origin.bare_guard(Keyword.get(opts, :transport, &Fetcher.fetcher_impl/3)))

    for {name, given} <- features do
      feature = Features.make_feature(name)
      S.getprop(feature, "init").(rootctx, H.deep(Map.put(given, "active", true)))
      S.setprop(client, "features", S.getprop(client, "features") ++ [feature])
    end

    wrap = Keyword.get(opts, :wrap, & &1)
    S.setprop(utility, "fetcher", wrap.(S.getprop(utility, "fetcher")))
    %{client: client, rootctx: rootctx}
  end

  # The context of a call on a point, nil for none.
  def called(rootctx, point \\ nil, ctrl \\ nil), do: Context.new(S.jm(["point", point, "ctrl", ctrl]), rootctx)

  # An API request on a point, as the pipeline hands one to the transport.
  def asked(stack, url, point \\ nil),
    do: Utility.fetcher(called(stack.rootctx, point), url, S.jm(["method", "GET", "headers", api_headers()]))

  # What the client masks in every call.
  def kept(stack), do: S.getprop(S.getprop(stack.rootctx, "cleancfg"), "values")

  def signatures(stack) do
    Enum.find_value(S.getprop(stack.client, "features"), 0, fn feature ->
      if S.getprop(feature, "name") == "hmac", do: S.getprop(feature, "signed")
    end)
  end

  def server_at(url), do: S.jm(["url", url])
  def servers(list), do: S.jm(["servers", S.jt(list)])
end
