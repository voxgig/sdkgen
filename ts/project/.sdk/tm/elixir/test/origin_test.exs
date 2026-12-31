# The API's origins are the client's base, the servers a point declares, for
# that point, the origins a link declares, for that link, and, without a base,
# the URL a direct call was given. A request to any other origin is built bare
# and sent bare.

defmodule ProjectName.OriginTest do
  use ExUnit.Case

  import ProjectName.OriginHarness, only: [scoped: 2]

  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.FeatureHarness, as: FH
  alias ProjectName.OriginHarness, as: OH
  alias ProjectName.{Fetcher, Omni, Origin, Utility}
  alias ProjectName.Option, as: O

  @bearer OH.bearer()
  @refreshed OH.refreshed()
  @opt OH.opt()
  @cookie OH.cookie()
  @stated "STATED-canary-l1k5m3"
  @base "https://api.example.test"

  setup_all do: OH.open()
  setup do: OH.fresh()

  defp skipped(why), do: IO.puts("SKIP origin: " <> why)

  defp lacking?(features) do
    case Enum.reject(features, &FH.has_feature/1) do
      [] ->
        false

      [name | _] ->
        skipped("this SDK was generated without the #{name} feature")
        true
    end
  end

  # The one arrival of a list.
  defp only(arrivals, label) do
    assert length(arrivals) == 1, "#{label}: #{inspect(arrivals)}"
    hd(arrivals)
  end

  defp status({res, _err}), do: S.getprop(res, "status")
  defp line(sent), do: "#{sent.method} #{sent.origin}#{sent.url}"
  defp signed?(sent), do: sent.headers["x-hmac"] != nil
  defp native(node), do: Map.new(H.entries(node))

  defp bare(stack, url, given), do: Fetcher.bare_request(OH.called(stack.rootctx), url, given)

  defp stated(method, headers) do
    given = S.jm(["method", method, "headers", H.deep(headers)])
    if method == "PUT", do: S.setprop(given, "body", "BYTES"), else: given
  end

  defp stated_headers, do: %{"content-type" => "application/octet-stream", "range" => "bytes=0-9"}

  # Refused naming a word, and none of these values.
  defp refused(label, {_, err}, word, values \\ []) do
    assert is_exception(err) and err.code == "binary_link_refused", "#{label}: #{inspect(err)}"
    assert String.contains?(err.msg, word), "#{label}: #{err.msg}"
    for value <- values, do: refute(String.contains?(err.msg, value), "#{label}: #{err.msg}")
  end

  # --- the origins of the API ----------------------------------------------------

  # A call, on a point where one is given, of a client with this base and these
  # values of its servers' variables.
  defp reaching(base, opts \\ []) do
    variable = S.jm(["variable", H.deep(Keyword.get(opts, :variable, %{}))])
    options = S.jm(["base", base, "server", variable, "auth", Omni.auth_off()])
    client = ProjectName.new(Omni.at_path(options))
    OH.called(ProjectName.get_root_ctx(client), Keyword.get(opts, :point))
  end

  defp owned(expected, ctx, url, link \\ nil),
    do: assert(Origin.api_origin?(ctx, url, link) == expected, "#{url}: not #{expected}")

  scoped "the client's base is the API's" do
    ctx = reaching(@base <> "/v1")

    for url <- [
          "https://api.example.test/v2/x",
          "https://API.example.test",
          "https://api.example.test:443/x",
          "HTTPS://api.example.test/v1/a?b=c#d",
          "https://user:pw@api.example.test/x"
        ],
        do: owned(true, ctx, url)

    for url <- [
          "http://api.example.test/v1/x",
          "https://api.example.test:8443/v1/x",
          "https://upload.example.test/v1/x",
          "https://example.test/v1",
          "https://api.example.test.evil.test/v1",
          "https://user:pw@api.example.test.evil.test/",
          "//api.example.test/x",
          "/v1/x",
          "v1/x",
          "",
          "not a url",
          "file:///etc/passwd",
          nil
        ],
        do: owned(false, ctx, url)
  end

  scoped "a URL that a transport could read another way names no origin" do
    for {url, origin} <- [
          {"https://a.example.test:443/x", "https://a.example.test"},
          {"http://a.example.test:80", "http://a.example.test"},
          {"https://a.example.test:/x", "https://a.example.test"},
          {"http://[::1]:8080/x", "http://[::1]:8080"},
          {"https://b.example.test\\@a.example.test/", ""},
          {"https://a.example.test\t/x", ""},
          {"https://a.example.test\n", ""},
          {"https://%61.example.test/", ""},
          {"https://a.example.test:99999/", ""},
          {"https://a.example.test:x/", ""},
          {"http://[::1", ""},
          {"https://", ""}
        ],
        do: assert(Origin.origin_of(url) == origin, inspect(url))
  end

  scoped "a declared server is the API's for its point alone" do
    point = OH.servers([OH.server_at("https://upload.example.test/api/2.0"), OH.server_at("https://{region}.example.test")])
    ctx = reaching(@base, point: point)
    upload = "https://upload.example.test/x"
    owned(true, ctx, upload)
    owned(false, ctx, "http://upload.example.test/x")
    owned(false, ctx, "https://{region}.example.test/x")
    owned(false, reaching(@base, point: S.jm([])), upload)
    owned(false, reaching(@base), upload)
  end

  scoped "a link's own is the API's for that link alone" do
    ctx = reaching(@base, point: S.jm([]))
    link = S.jm(["origins", S.jt(["https://files.example.test"])])
    file = "https://files.example.test/f"
    assert Origin.link_origins(link) == ["https://files.example.test"]
    owned(true, ctx, file, link)
    owned(false, ctx, file)
    owned(false, ctx, file, S.jm(["origins", S.jt([])]))
    owned(false, ctx, "https://files.example.test:444/f", link)
  end

  scoped "a client without a base has none" do
    ctx = reaching("", point: OH.servers([OH.server_at("/relative")]))
    for url <- [@base <> "/x", "/relative", ""], do: owned(false, ctx, url)
  end

  scoped "a direct call's URL is the API's without a base" do
    for {base, given} <- [{"", true}, {@base, false}] do
      ctx = reaching(base)
      S.setprop(S.getprop(ctx, "out"), "direct", S.jm(["path", "https://files.example.test/direct", "query", S.jm([])]))
      owned(given, ctx, "https://files.example.test/elsewhere")
      owned(not given, ctx, @base <> "/elsewhere")
    end
  end

  # --- the origins that the client's own tls trust judges ------------------------

  scoped "the tls trust holds there, and where a request that is not bare began" do
    {api, files} = {@base <> "/x", "https://files.example.test/f"}
    moved = "https://eu.example.test/x"
    bare = Origin.mark_bare(files, S.jm([]))
    own = reaching(@base)
    declared = reaching(@base, point: OH.servers([OH.server_at("https://files.example.test")]))

    for {ctx, url, first, fetchdef, held} <- [
          {own, api, api, nil, true},
          {own, files, api, nil, false},
          {own, "http://api.example.test/x", api, nil, false},
          # A chain that comes back, and a server that the operation declares.
          {own, api, files, nil, true},
          {declared, files, api, nil, true},
          # A request that a feature sent elsewhere, credentials and all.
          {own, moved, moved, nil, true},
          {own, files, moved, nil, false},
          {own, files, files, bare, false},
          {own, api, files, bare, true}
        ],
        do: assert(Origin.trust_holds?(ctx, url, first, fetchdef) == held, "#{url} after #{first}")
  end

  # --- a declared server as the client reaches it --------------------------------

  defp templated(url, template, variables),
    do: H.deep(%{"url" => url, "template" => template, "variables" => variables})

  scoped "a server takes the caller's variables by name" do
    eu = "https://eu.files.example.test/v1"
    server = templated(eu, "https://{region}.files.example.test/{version}", %{"region" => "eu", "version" => "v1"})
    given = reaching(@base, variable: %{"region" => "us", "other" => "x"})
    assert Origin.server_url(reaching(@base), server) == {eu, []}
    assert Origin.server_url(given, server) == {"https://us.files.example.test/v1", []}
    # Without the template, only a variable the URL still names can be given.
    assert Origin.server_url(given, H.without(server, "template")) == {eu, []}
  end

  scoped "a server's variable without a value is missing" do
    server = OH.server_at("https://{tenant}.example.test")
    assert Origin.server_url(reaching(@base), server) == {"https://{tenant}.example.test", ["tenant"]}
    mock = ProjectName.test(nil, Omni.at_path(S.jm(["base", @base])))
    ctx = OH.called(ProjectName.get_root_ctx(mock))
    assert Origin.server_url(ctx, server) == {"https://test-tenant.example.test", []}
  end

  scoped "a relative server is read against the base" do
    ctx = reaching(@base <> "/v2/")
    assert Origin.server_url(ctx, OH.server_at("/upload")) == {@base <> "/upload", []}
    assert Origin.server_url(ctx, OH.server_at("upload")) == {@base <> "/v2/upload", []}
    next = "/open?next=https://files.example.test/a"
    assert Origin.server_url(ctx, OH.server_at(next)) == {@base <> next, []}
    assert Origin.server_url(reaching(@base <> "/v2"), OH.server_at("?version=2")) == {@base <> "/v2?version=2", []}
  end

  scoped "a variable that opens the URL stands for its origin" do
    files = "https://files.example.test/files"
    server = templated(files, "{origin}/files", %{"origin" => "files.example.test"})
    hosted = OH.server_at("{host}/v1")
    given = &reaching(@base <> "/v2/", variable: &1)
    assert Origin.server_url(given.(%{}), server) == {files, []}
    assert Origin.server_url(given.(%{"origin" => "http://localhost:9000"}), server) == {"http://localhost:9000/files", []}
    assert Origin.server_url(given.(%{"host" => "eu.example.test:8443"}), hosted) == {"https://eu.example.test:8443/v1", []}
    assert Origin.server_url(given.(%{"host" => "/up"}), hosted) == {@base <> "/up/v1", []}
    assert Origin.server_url(given.(%{}), hosted) == {"{host}/v1", ["host"]}
  end

  scoped "a server's variable may be named with hyphens" do
    url = "https://upload.box.test/api/2.0"
    server = templated(url, "https://{box-upload-server}/api/2.0", %{"box-upload-server" => "upload.box.test"})
    given = reaching(@base, variable: %{"box-upload-server" => "eu.box.test"})
    assert Origin.server_url(reaching(@base), server) == {url, []}
    assert Origin.server_url(given, server) == {"https://eu.box.test/api/2.0", []}
    tenant = "https://{tenant-id}.example.test"
    assert Origin.server_url(reaching(@base), OH.server_at(tenant)) == {tenant, ["tenant-id"]}
  end

  scoped "a server names the origin it is reached at" do
    eu = templated("https://eu.example.test", "https://{region}.example.test", %{"region" => "eu"})
    us = reaching(@base, variable: %{"region" => "us"}, point: OH.servers([eu]))
    owned(true, us, "https://us.example.test/f")
    owned(false, us, "https://eu.example.test/f")
    tenant = OH.servers([OH.server_at("https://{tenant}.example.test")])
    owned(false, reaching(@base, point: tenant), "https://acme.example.test/f")
  end

  # --- a request to another origin is built bare and sent bare -------------------

  defp signer(wrap \\ & &1) do
    OH.stack(if(FH.has_feature("hmac"), do: [{"hmac", %{}}], else: []), wrap: wrap)
  end

  # A client that signs, and refreshes its token on these statuses.
  defp refresher(statuses, wrap \\ & &1) do
    OH.stack([{"hmac", %{}}, {"secrets", OH.refreshing(statuses)}],
      wrap: wrap, schemes: [OH.hmac_scheme(), OH.bearer_scheme()])
  end

  # A call the API refuses once, after one for the client's credentials, so it
  # starts with them held.
  defp refreshed(stack) do
    assert status(OH.asked(stack, OH.api() <> "/ok")) == 200
    OH.reset()
    assert status(OH.asked(stack, OH.api() <> "/guarded")) == 200
    assert OH.refreshes() == 1
  end

  scoped "control: the API gets every credential" do
    unless lacking?(["hmac", "secrets"]) do
      refreshed(refresher([403]))
      sent = Enum.filter(OH.arrivals(:api), &(&1.url == "/guarded"))
      assert length(sent) == 2
      assert OH.holds?(List.last(sent), @refreshed)
      for one <- sent, do: assert(signed?(one) and one.headers["x-opt"] == @opt, inspect(one))
    end
  end

  scoped "another origin gets nothing of the client's" do
    unless lacking?(["hmac", "secrets"]) do
      stack = refresher([403])
      refreshed(stack)
      before = OH.signatures(stack)
      OH.reset()

      for {method, path, status} <- [{"GET", "/denied", 403}, {"PUT", "/denied", 403}, {"GET", "/unauthorized", 401}, {"HEAD", "/landed", 200}],
          do: assert(status(bare(stack, OH.declared() <> path, stated(method, stated_headers()))) == status, "#{method} #{path}")

      assert OH.refreshes() == 0
      assert OH.signatures(stack) == before
      assert OH.arrivals(:api) == []
      assert length(OH.arrivals(:other)) == 4

      for sent <- OH.arrivals(:other) do
        assert OH.leaked(sent) == [], inspect(sent)
        assert Map.take(sent.headers, ["content-type", "range"]) == stated_headers(), inspect(sent)
        assert sent.headers["user-agent"] == nil, inspect(sent)
      end
    end
  end

  scoped "a stated credential is sent as stated, and masked" do
    stack = signer()
    ctx = OH.called(stack.rootctx)
    token = "Token " <> @stated
    refute Utility.clean_secret(ctx, "x-note", token)
    headers = %{"authorization" => token, "x-amz-meta-note" => "kept"}
    assert status(Fetcher.bare_request(ctx, OH.landed(), stated("GET", headers))) == 200
    sent = only(OH.arrivals(:other), "the request")
    assert Map.take(sent.headers, ["authorization", "x-amz-meta-note"]) == headers
    refute signed?(sent)
    assert Utility.clean_secret(ctx, "x-note", token)
    cleaned = Utility.clean(ctx, S.jm(["note", "the token is " <> @stated]))
    refute String.contains?(S.getprop(cleaned, "note"), @stated)
    refute Utility.clean_secret(OH.called(stack.rootctx), "x-note", token), "a later call masks it"
    refute Enum.any?(OH.kept(stack), &String.contains?(&1, @stated)), "the client keeps it"
  end

  # A file read as it arrives.
  defp reading, do: S.jm(["slot", "body", "direction", "read"])

  scoped "a redirect names a capability of its call alone" do
    stack = signer()
    kept = OH.kept(stack)
    seen = Enum.join(["CAPSIG"] ++ OH.capability() ++ [OH.signed()], " ")
    hidden = "CAPSIG [redacted] [redacted] [redacted] [redacted]"
    plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    download = OH.called(stack.rootctx)
    fetchdef = S.jm(["method", "GET", "headers", OH.api_headers(), "transfer", reading()])
    assert status(Utility.fetcher(download, OH.api() <> "/signed", fetchdef)) == 200
    only(OH.arrivals(:other), "the redirect")
    assert Utility.clean(download, seen) == hidden
    assert Utility.clean(download, plain) == plain

    # An answer that names a resource there, as the create of an upload session does.
    create = OH.called(stack.rootctx, S.jm([]))
    spec = ProjectName.Spec.new(S.jm(["base", OH.api(), "path", "created", "method", "POST"]))
    S.setprop(create, "spec", spec)
    assert status(Utility.make_request(create)) == 201
    assert Utility.clean(create, seen) == hidden
    assert Utility.clean(create, plain) == plain

    assert OH.kept(stack) == kept, "the client keeps what a redirect names"
    assert Utility.clean(OH.called(stack.rootctx), seen) == seen
  end

  # An attempt under a deadline runs in a process of its own.
  scoped "a secret that a timed attempt registers stays with its call" do
    unless lacking?(["timeout"]) do
      secret = "ATTEMPT-canary-t5v8n2"

      registers = fn ctx, _url, _fetchdef ->
        Utility.clean_add_call(ctx, secret)
        {FH.make_response(200, S.jm([]), S.jm(["content-type", "application/json"])), nil}
      end

      stack = OH.stack([{"timeout", %{"ms" => 5000}}], transport: registers)
      ctx = OH.called(stack.rootctx)
      assert status(Utility.fetcher(ctx, OH.api() <> "/ok", stated("GET", %{}))) == 200
      assert Utility.clean(ctx, secret) == "[redacted]"
      assert Utility.clean(OH.called(stack.rootctx), secret) == secret
    end
  end

  scoped "a hop of a bare request is never signed" do
    unless lacking?(["hmac"]) do
      stack = signer()
      token = "Token " <> @stated

      for path <- ["/hop-same", "/hop"],
          do: assert(status(bare(stack, OH.declared() <> path, stated("GET", %{"authorization" => token}))) == 200, path)

      assert OH.signatures(stack) == 0

      assert Enum.map(OH.arrivals(:other), &{line(&1), &1.headers["authorization"], signed?(&1)}) == [
               {"GET #{OH.declared()}/hop-same", token, false},
               {"GET #{OH.landed()}", token, false},
               {"GET #{OH.declared()}/hop", token, false},
               {"GET #{OH.otherhost()}/landed", nil, false}
             ]
    end
  end

  # The definition with its headers copied and one set.
  defp heading(fetchdef, name, value),
    do: OH.with_value(fetchdef, "headers", OH.with_value(S.getprop(fetchdef, "headers"), name, value))

  defp adds(name, value),
    do: fn inner -> fn ctx, url, fetchdef -> inner.(ctx, url, heading(fetchdef, name, value)) end end

  defp adds_in_place(name, value) do
    fn inner ->
      fn ctx, url, fetchdef ->
        S.setprop(S.getprop(fetchdef, "headers"), name, value)
        inner.(ctx, url, fetchdef)
      end
    end
  end

  scoped "a wrapper that changes a bare request's headers fails it" do
    for {label, name, wrap} <- [
          {"adds", "x-added", adds("x-added", "added-value")},
          {"adds in place", "x-added", adds_in_place("X-Added", "added-value")},
          {"changes", "range", adds("range", "bytes=0-99999")},
          {"adds a number", "x-added", adds("x-added", 99999)},
          {"adds a list", "x-added", adds("x-added", S.jt(["added-value", "b"]))}
        ],
        stack <- [OH.stack([], wrap: wrap), signer(wrap)] do
      OH.fresh()

      for method <- ["GET", "HEAD", "PUT"],
          do: refused(label, bare(stack, OH.landed(), stated(method, stated_headers())), name, ["added-value", "99999"])

      assert OH.arrivals(:other) == [], label
      assert status(OH.asked(stack, OH.api() <> "/ok")) == 200, label
    end
  end

  scoped "a wrapper that moves a bare request fails it" do
    moved = OH.otherhost() <> "/moved"

    for {word, wrap} <- [
          {"URL", fn inner -> fn ctx, _url, fetchdef -> inner.(ctx, moved, fetchdef) end end},
          {"method", fn inner -> fn ctx, url, fetchdef -> inner.(ctx, url, OH.with_value(fetchdef, "method", "POST")) end end}
        ] do
      refused(word, bare(OH.stack([], wrap: wrap), OH.landed(), stated("GET", %{})), word)
      assert OH.arrivals() == [], word
    end
  end

  # Only a method and headers, as a wrapper that builds a definition afresh
  # gives them, sent to `to`, nil for where it was going, with headers added.
  defp rebuilds(to, added) do
    fn inner ->
      fn ctx, url, fetchdef ->
        headers = Map.merge(native(S.getprop(fetchdef, "headers")), added)
        inner.(ctx, to || url, S.jm(["method", S.getprop(fetchdef, "method"), "headers", H.deep(headers)]))
      end
    end
  end

  defp authorized, do: %{"authorization" => "Bearer " <> @bearer}

  scoped "a rebuilt bare request is still sent bare" do
    unless lacking?(["hmac", "secrets"]) do
      stack = refresher([401, 403], rebuilds(nil, %{}))
      ctx = OH.called(stack.rootctx)
      given = stated("GET", %{"range" => "bytes=0-9"})
      assert status(Fetcher.bare_request(ctx, OH.declared() <> "/unauthorized", given)) == 401
      assert OH.signatures(stack) == 0
      sent = only(OH.arrivals(), "the request")
      assert OH.leaked(sent) == []
      assert sent.headers["range"] == "bytes=0-9"
      assert Origin.bare_calls(ctx) == []

      OH.reset()
      stack = refresher([401, 403], rebuilds(nil, authorized()))
      refused("rebuilt with a header", bare(stack, OH.landed(), stated("GET", %{})), "authorization", [@bearer])
      assert OH.arrivals() == []
    end
  end

  scoped "a wrapper that rebuilds a bare request and moves it fails it" do
    unless lacking?(["hmac", "secrets"]) do
      for to <- [OH.landed() <> "?added=1", OH.otherhost() <> "/moved"], added <- [%{}, authorized()] do
        stack = refresher([401, 403], rebuilds(to, added))
        refused(to, bare(stack, OH.landed(), stated("GET", %{})), "URL", [@bearer])
        assert OH.signatures(stack) == 0, to
        assert OH.arrivals() == [], to
      end
    end
  end

  scoped "a request to the API beside a bare one of its call is the API's" do
    unless lacking?(["hmac"]) do
      # Asks the API first, on the bare request's own call.
      asks = fn inner ->
        fn ctx, url, fetchdef ->
          own = inner.(ctx, OH.api() <> "/ok", S.jm(["method", "GET", "headers", S.jm([])]))
          send(self(), {:own, status(own)})
          inner.(ctx, url, fetchdef)
        end
      end

      assert status(bare(signer(asks), OH.landed(), stated("GET", %{}))) == 200
      assert_received {:own, 200}

      assert Enum.map(OH.arrivals(), &{line(&1), signed?(&1)}) ==
               [{"GET #{OH.api()}/ok", true}, {"GET #{OH.landed()}", false}]
    end
  end

  scoped "a header added under another spelling is refused" do
    stack = OH.stack([], wrap: adds_in_place("Authorization", "Bearer " <> @bearer))
    given = stated("GET", %{"authorization" => "Token " <> @stated})
    refused("respelled", bare(stack, OH.landed(), given), "authorization", [@bearer, @stated])
    assert OH.arrivals() == []
  end

  # Headers are read from a map node alone, and each value the transport writes
  # is the text of the one helper, a number's and a list's too.
  scoped "headers are read as the transport reads them" do
    for headers <- [
          S.jt([S.jt(["authorization", "Bearer " <> @bearer])]),
          [{"authorization", "Bearer " <> @bearer}],
          %{"authorization" => "Bearer " <> @bearer},
          "authorization: Bearer " <> @bearer
        ] do
      wrap = fn inner -> fn ctx, url, fetchdef -> inner.(ctx, url, OH.with_value(fetchdef, "headers", headers)) end end
      result = bare(OH.stack([], wrap: wrap), OH.landed(), stated("GET", %{}))
      refused(inspect(headers), result, "carries headers that cannot be read", [@bearer])
      assert OH.arrivals() == [], inspect(headers)
    end

    headers = %{"x-count" => 5, "x-list" => ["a", 2], "x-on" => true}
    assert status(bare(OH.stack(), OH.landed(), stated("GET", headers))) == 200
    sent = only(OH.arrivals(:other), "the request")
    assert Map.take(sent.headers, Map.keys(headers)) == %{"x-count" => "5", "x-list" => "a,2", "x-on" => "true"}
  end

  scoped "a bare request's streamed body arrives, and its operation keeps its own" do
    ctx = OH.called(OH.stack().rootctx)
    S.setprop(ctx, "spec", S.jm(["body", "the operation's own"]))
    given = OH.with_value(stated("PUT", %{}), "body", Stream.map(["STREAMED-", "BYTES"], & &1))
    assert status(Fetcher.bare_request(ctx, OH.landed(), given)) == 200
    assert only(OH.arrivals(:other), "the request").body == "STREAMED-BYTES"
    assert S.getpath(ctx, "spec.body") == "the operation's own"
  end

  scoped "every transport feature passes a bare request as it is" do
    for {name, options} <- [
          {"cache", %{}},
          {"cost", %{"header" => "x-cost"}},
          {"hmac", %{}},
          {"netsim", %{}},
          {"proxy", %{"url" => "http://proxy.example.test:3128"}},
          {"ratelimit", %{"rate" => 100}},
          {"retry", %{}},
          {"secrets", OH.refreshing([401, 403])},
          {"timeout", %{"ms" => 5000}}
        ],
        FH.has_feature(name) do
      test = self()

      denies = fn _ctx, _url, fetchdef ->
        send(test, {:handed, Origin.bare?(fetchdef), S.getprop(fetchdef, "credentials"), native(S.getprop(fetchdef, "headers"))})
        {FH.make_response(403, S.jm([]), S.jm(["content-type", "application/json"])), nil}
      end

      stack = OH.stack([{name, options}], transport: denies)
      assert status(bare(stack, OH.declared() <> "/denied", stated("GET", stated_headers()))) == 403, name
      headers = stated_headers()
      assert_received {:handed, true, "omit", ^headers}, name
      refute_received {:handed, _, _, _}, name
    end

    assert OH.arrivals() == []
  end

  # --- the redirect loop asks api_origin? ----------------------------------------

  # A point that declares a server on an origin of its own.
  defp declaring, do: OH.servers([OH.server_at(OH.declared() <> "/api/2.0")])

  scoped "a redirect to a declared server keeps the credential" do
    assert status(OH.asked(OH.stack(), OH.api() <> "/up", declaring())) == 200
    sent = only(OH.arrivals(:other), "the redirect")
    assert line(sent) == "GET " <> OH.landed()
    assert Map.take(sent.headers, S.keysof(OH.api_headers())) == native(OH.api_headers())
  end

  scoped "a redirect elsewhere drops the credential" do
    for {path, point} <- [{"/up-other", declaring()}, {"/up", S.jm([])}, {"/up", nil}] do
      OH.fresh()
      assert status(OH.asked(OH.stack(), OH.api() <> path, point)) == 200, path
      sent = only(OH.arrivals(:other), path)
      assert Map.take(sent.headers, S.keysof(OH.api_headers())) == %{"x-opt" => @opt}, path
    end
  end

  scoped "a hop between two of the API's origins is signed again" do
    unless lacking?(["hmac"]) do
      stack = signer()
      assert status(OH.asked(stack, OH.api() <> "/up", declaring())) == 200
      assert OH.signatures(stack) == 2
      [first, again] = Enum.map(OH.arrivals(), & &1.headers["x-hmac"])
      assert is_binary(first) and is_binary(again) and first != again
    end
  end

  scoped "a chain that left the API is never signed again" do
    unless lacking?(["hmac"]) do
      stack = signer()
      assert status(OH.asked(stack, OH.api() <> "/away-back", declaring())) == 200
      assert OH.signatures(stack) == 1

      assert Enum.map(OH.arrivals(), &{&1.at, &1.url, signed?(&1)}) ==
               [{:api, "/away-back", true}, {:other, "/back", false}, {:api, "/home", false}]
    end
  end

  # A whole answer, a raw one and a file read as it arrives.
  scoped "every answer names the URL that gave it" do
    for {label, point, transfer} <- [
          {"whole", S.jm([]), nil},
          {"raw", S.jm(["response", S.jm(["kind", "raw"])]), nil},
          {"a file", S.jm([]), reading()}
        ],
        {path, landed} <- [{"/up-other", OH.otherhost() <> "/landed"}, {"/ok", OH.api() <> "/ok"}] do
      ctx = OH.called(OH.stack().rootctx, point, if(transfer, do: S.jm(["transfer", transfer])))
      fetchdef = S.jm(["method", "GET", "headers", OH.api_headers()])
      if transfer, do: S.setprop(fetchdef, "transfer", transfer)
      {res, err} = Utility.fetcher(ctx, OH.api() <> path, fetchdef)
      assert err == nil, "#{label}: #{inspect(err)}"
      assert S.getprop(res, "url") == landed, label
      assert (S.getprop(res, "stream") != nil) == (transfer != nil), label
    end
  end

  # --- what a generated client sends to another origin ---------------------------

  # The first entity, by name, whose load the config declares at one point with
  # no path parameter; nil, saying why, where there is none. A plain load takes
  # no action and gives no bytes.
  defp loadable do
    config = ProjectName.Config.shared_config()

    found =
      Enum.find(Enum.sort(S.keysof(S.getprop(config, "entity"))), fn name ->
        case H.elements(S.getpath(config, "entity.#{name}.op.load.points")) do
          [point] ->
            S.getprop(S.getprop(point, "select"), "$action") == nil and
              S.getprop(S.getprop(point, "response"), "binary") != true and
              not Enum.any?(H.elements(S.getprop(point, "parts")), &(is_binary(&1) and String.starts_with?(&1, "{")))

          _ ->
            false
        end
      end)

    if found == nil, do: skipped("this SDK has no entity whose load takes no path parameter")
    found
  end

  # A client's load of an entity whose operation declares these servers, nil
  # for its own: the error it ended in, if any.
  defp load(options, name, servers) do
    client = OH.made(options)
    root = ProjectName.get_root_ctx(client)
    declare = fn points -> S.jt([OH.with_value(S.getelem(points, 0), "servers", S.jt(servers))]) end

    if servers != nil,
      do: S.setprop(root, "config", OH.changed(S.getprop(root, "config"), ["entity", name, "op", "load", "points"], declare))

    entity = Omni.entity(client, name)

    try do
      S.getprop(entity, "_module").load(entity, S.jm([]), S.jm([]))
      nil
    rescue
      err -> err
    end
  end

  # A load whose subject is what it sends: not every operation reads this answer.
  defp loaded(options, name, servers \\ nil) do
    err = load(options, name, servers)
    if err != nil, do: IO.puts("origin: the load ended in " <> Exception.message(err))
  end

  # The options of a client holding a credential its scheme sends as given,
  # where this SDK declares one, else its auth is off; and whether it holds one.
  defp credentialed(base) do
    held = if Omni.sets() != [], do: Omni.keyed(Omni.bound(S.jm([]), key: @bearer), Omni.raw())
    options = held || S.jm([])
    S.setpath(options, Omni.id_home("auth.active"), held != nil)
    S.setpath(options, "headers", S.jm(["x-opt", @opt, "cookie", "origin-probe=" <> @cookie]))
    if base != nil, do: S.setpath(options, "base", base)
    {options, held != nil}
  end

  # Whether this SDK's credential is itself a header named Cookie, which the API
  # is then sent in place of the options'.
  defp replaced? do
    held = Omni.keyed(Omni.bound(S.jm([]), key: @bearer), Omni.raw())
    auth = held && S.getprop(Omni.scheme_of(held), "auth")
    S.getprop(auth, "in") not in ["query", "cookie"] and String.downcase(S.getprop(auth, "name") || "") == "cookie"
  end

  # The caller's own cookie, beside which the SDK may place its credential's.
  defp cookie_held?(sent) do
    replaced?() or ("origin-probe=" <> @cookie) in String.split(Map.get(sent.headers, "cookie", ""), "; ")
  end

  defp asking(url), do: S.jm(["path", url, "method", "GET"])

  scoped "direct() sends its credential where the client has no base" do
    {options, keyed} = credentialed("")
    url = OH.otherhost() <> "/direct"

    if keyed do
      client = OH.made(options)
      {prepared, _} = ProjectName.prepare(client, asking(url))

      if String.starts_with?(H.strv(S.getprop(prepared, "url")), url) do
        res = ProjectName.direct(client, asking(url))
        assert S.getprop(res, "ok") == true, inspect(S.getprop(res, "err"))
        assert OH.arrivals(:api) == []
        sent = only(OH.arrivals(:other), "the call")
        assert sent.origin == OH.otherhost()
        assert OH.holds?(sent, @bearer) and cookie_held?(sent), inspect(sent)
        assert sent.headers["x-opt"] == @opt
      else
        skipped("direct() sends no absolute URL as given here: the URL join drops a slash of its scheme")
      end
    else
      skipped(Omni.unraw())
    end
  end

  scoped "direct() sends to the base where the client has one" do
    {options, _} = credentialed(OH.api())
    ProjectName.direct(OH.made(options), asking(OH.otherhost() <> "/direct"))
    assert length(OH.arrivals(:api)) == 1
    assert OH.arrivals(:other) == []
  end

  # A base with a path of its own, so no route of an SDK is one of the server's.
  @based "/based"
  defp based, do: credentialed(OH.api() <> @based)

  # What follows the base in a request's URL.
  defp beyond(sent), do: String.replace_prefix(sent.url, @based, "")

  # The request of a load at the API.
  defp route(name) do
    loaded(elem(based(), 0), name)
    sent = only(OH.arrivals(:api), "a load at the API")
    OH.reset()
    sent
  end

  # Whether the API's one arrival has a body: a redirect to another origin
  # carries none, and so ends there.
  defp ends_with_its_body?(first) do
    if first.body != "", do: assert(OH.arrivals(:other) == [])
    first.body != ""
  end

  scoped "a client's redirect to a declared server keeps its credential" do
    name = loadable()
    {options, keyed} = based()

    cond do
      name == nil ->
        :ok

      not keyed ->
        skipped(Omni.unraw())

      true ->
        OH.redirect_to(OH.landed())
        loaded(options, name, [OH.server_at(OH.declared())])
        first = only(OH.arrivals(:api), "the request")

        cond do
          ends_with_its_body?(first) ->
            :ok

          not OH.header_holds?(first, @bearer) ->
            skipped("this SDK places its credential outside the headers, where a redirect's Location replaces it")

          true ->
            sent = only(OH.arrivals(:other), "the redirect")
            assert sent.origin <> sent.url == OH.landed()
            assert OH.header_holds?(sent, @bearer) and cookie_held?(sent), inspect(sent)
            assert sent.headers["x-opt"] == @opt
        end
    end
  end

  # The server variables the API's own base names and leaves empty, each at test
  # mode's value: a client that gives no base is refused where one is missing.
  defp own_variables do
    defaults = S.getprop(ProjectName.Config.shared_config(), "options")
    held = O.walk(defaults, O.path("server.variable"))

    for [_, name] <- Regex.scan(~r/\{([^{}]+)\}/, H.strv(O.walk(defaults, O.path("base")))),
        S.getprop(held, name) in [nil, ""],
        into: %{},
        do: {name, "test-" <> name}
  end

  # A client that gives no base, and these values of its servers' variables.
  defp baseless(variables \\ %{}) do
    {options, _} = credentialed(nil)
    given = Map.merge(own_variables(), variables)
    if given != %{}, do: S.setpath(options, "server.variable", H.deep(given))
    options
  end

  defp sent_elsewhere(own, path, label) do
    assert Enum.map(OH.arrivals(:other), &line/1) == ["#{own.method} #{OH.declared()}/#{path}#{beyond(own)}"], label
  end

  scoped "an operation goes to the server it declares" do
    if name = loadable() do
      own = route(name)
      servers = [OH.server_at(OH.declared() <> "/up")]
      loaded(baseless(), name, servers)
      sent_elsewhere(own, "up", "the declared server")
      assert OH.arrivals(:api) == []
      {options, keyed} = based()
      if keyed, do: assert(OH.holds?(only(OH.arrivals(:other), "the declared server"), @bearer))

      OH.reset()
      loaded(options, name, servers)
      assert OH.arrivals(:other) == []
      assert beyond(only(OH.arrivals(:api), "the caller's base")) == beyond(own)
    end
  end

  defp required(err, name, url) do
    assert is_exception(err) and err.code == "server_var_required", "#{url}: #{inspect(err)}"

    assert String.contains?(err.msg,
             "The server variable '#{name}' is required: operation \"load\" is sent to #{url}, which has " <>
               "no default for it. Pass it in the SDK option #{O.path("server.variable")}."), err.msg

    assert OH.arrivals() == []
  end

  # A server that leaves one variable of its path to the caller.
  defp leaving(url, name), do: [H.deep(%{"url" => url, "variables" => %{name => ""}})]

  scoped "a declared server's variable is the caller's to give" do
    if name = loadable() do
      own = route(name)
      url = OH.declared() <> "/{zzver}"
      loaded(baseless(%{"zzver" => "v9"}), name, leaving(url, "zzver"))
      sent_elsewhere(own, "v9", "with its variable")
      OH.reset()
      required(load(baseless(), name, leaving(url, "zzver")), "zzver", url)
    end
  end

  # A variable the option's own record gives a default, which a caller's map replaces.
  scoped "the server.variable option's own default fills a declared server" do
    entry = O.entry("server.variable")
    default = if entry != nil and entry["active"] == true, do: O.texts(H.deep(entry["default"])), else: %{}
    given = Enum.find(Enum.sort(default), fn {_, value} -> value != "" end)

    cond do
      given == nil ->
        skipped("this SDK's server.variable option has no default of its own")

      own_variables() != %{} ->
        skipped("this API's own base names a server variable, so a client that sets none is refused")

      name = loadable() ->
        {variable, value} = given
        own = route(name)
        url = "#{OH.declared()}/{#{variable}}"
        loaded(baseless(), name, leaving(url, variable))
        sent_elsewhere(own, value, "the option's own default")
        OH.reset()
        loaded(baseless(%{variable => "z2"}), name, leaving(url, variable))
        sent_elsewhere(own, "z2", "the caller's")
        OH.reset()
        required(load(baseless(%{"zzver" => "v9"}), name, leaving(url, variable)), variable, url)

      true ->
        :ok
    end
  end

  defp built(url), do: Origin.mark_bare(url, stated("GET", %{"range" => "bytes=0-9"}))

  scoped "the check is in front of a caller's fetch and fetcher, and of the mock" do
    test = self()
    file = OH.declared() <> "/file"

    takes = fn url, fetchdef ->
      send(test, {:taken, url, S.getprop(fetchdef, "credentials"), native(S.getprop(fetchdef, "headers"))})
      {FH.make_response(200, S.jm([]), S.jm(["content-type", "application/json"])), nil}
    end

    supplied = fn options -> OH.made(S.jm(["base", OH.api(), "auth", Omni.auth_off()] ++ options)) end

    clients = [
      {"system.fetch", supplied.(["system", S.jm(["fetch", takes])])},
      {"utility.fetcher", supplied.(["utility", S.jm(["fetcher", fn _ctx, url, fetchdef -> takes.(url, fetchdef) end])])},
      {"the mock", ProjectName.test(nil, Omni.at_path(S.jm(["base", OH.api()])))}
    ]

    for {label, client} <- clients do
      ctx = OH.called(ProjectName.get_root_ctx(client))
      added = heading(built(file), "authorization", "Bearer " <> @bearer)
      refused(label, Utility.fetcher(ctx, file, added), "authorization", [@bearer])
      refused(label, Utility.fetcher(ctx, OH.otherhost() <> "/file", built(file)), "URL")
      refute_received {:taken, _, _, _}, label
    end

    for {label, client} <- Enum.take(clients, 2) do
      assert status(Utility.fetcher(OH.called(ProjectName.get_root_ctx(client)), file, built(file))) == 200, label
      assert_received {:taken, ^file, "omit", %{"range" => "bytes=0-9"} = headers}, label
      assert map_size(headers) == 1, label
    end
  end

  scoped "a client's redirect elsewhere drops its credential" do
    if name = loadable() do
      for {to, servers} <- [{OH.otherhost() <> "/landed", [OH.server_at(OH.declared())]}, {OH.landed(), nil}] do
        OH.fresh()
        OH.redirect_to(to)
        loaded(elem(based(), 0), name, servers)

        unless ends_with_its_body?(only(OH.arrivals(:api), "the request")) do
          sent = only(OH.arrivals(:other), to)
          assert Map.take(sent.headers, ["authorization", "cookie", "x-opt"]) == %{"x-opt" => @opt}, to
          refute OH.holds?(sent, @bearer), to
        end
      end
    end
  end

  scoped "a bare request is found by its definition or by its call" do
    ctx = OH.called(OH.stack().rootctx)
    file = OH.declared() <> "/file"
    fetchdef = Origin.mark_bare(file, stated("put", %{"Range" => " bytes=0-9 "}))
    record = S.getprop(fetchdef, "bare")
    assert record == %Origin.Bare{url: file, method: "PUT", headers: %{"range" => "bytes=0-9"}}

    plain = stated("PUT", %{})
    assert Origin.bare_of(ctx, file, fetchdef) == record
    assert Origin.bare_of(ctx, file, plain) == nil
    S.setprop(S.getprop(ctx, "out"), "bare", [record])
    assert Origin.bare_of(ctx, file, plain) == record
    assert Origin.bare_of(ctx, OH.otherhost() <> "/other", plain) == record
    assert Origin.bare_of(ctx, OH.api() <> "/ok", plain) == nil
  end
end
