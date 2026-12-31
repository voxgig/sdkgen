# ProjectName SDK pipeline test
#
# Direct unit tests for the operation-pipeline utilities. The generated entity
# tests exercise the happy path; these drive the error and edge branches
# (missing spec/response/result, 4xx handling, transport failures, feature
# ordering, auth placement) that a normal success-path op never reaches.
# All utilities are reached through the client's utility view, so this suite is
# API-agnostic.

# A fake entity module for the make_result list-wrapping test: make/1 spawns a
# record carrying the shared collector, data_set/2 pushes each entry onto it.
defmodule ProjectName.PipelineFakeEntity do
  alias Voxgig.Struct, as: S

  def make(entity), do: S.jm(["_collector", S.getprop(entity, "_collector")])

  def data_set(rec, entry) do
    col = S.getprop(rec, "_collector")
    S.setprop(col, S.size(col), entry)
    rec
  end
end

defmodule ProjectName.PipelineJSONError do
  defexception message: "no json"
end

defmodule ProjectName.PipelineTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Utility, Context, Plain, Spec, Result, Response, Omni}
  alias ProjectName.Option, as: O

  defp client, do: ProjectName.test()

  defp make_ctx(client, opname \\ "load") do
    Context.new(S.jm(["opname", opname, "ctrl", S.jm([])]), ProjectName.get_root_ctx(client))
  end

  # A context with options of its own, read as make_options would read them:
  # at this SDK's paths, and without the client's table.
  defp own(ctx, options) do
    S.setprop(ctx, "options", Omni.at_path(options))
    S.setprop(ctx, "optable", nil)
    ctx
  end

  # Transport-shaped response node with a re-readable body + lowercase headers.
  defp resp(status, data \\ nil, headers \\ nil) do
    h = S.jm([])

    if headers != nil do
      Enum.each(H.entries(headers), fn {k, v} -> S.setprop(h, String.downcase(to_string(k)), v) end)
    end

    Response.new(
      S.jm([
        "status", status,
        "statusText", if(status < 400, do: "OK", else: "ERR"),
        "body", "body",
        "json", fn -> data end,
        "headers", h
      ])
    )
  end

  defp spec_of(map \\ %{}) do
    Spec.new(H.deep(Map.merge(%{"step" => "s", "method" => "GET", "headers" => %{}}, map)))
  end

  defp request_spec, do: spec_of(%{"base" => "http://h", "path" => "a"})

  # Override the client utility's fetcher (or another member) in place.
  defp util_override(c, key, fun) do
    S.setprop(ProjectName.get_utility(c), key, fun)
    c
  end

  # === feature order ===

  # make_options resolves the feature add-order into the table's featureorder
  # slot: a map defaults test-first (so the test mock is the base transport),
  # an explicit array preserves the developer order, and a map without test is
  # deterministic (names sorted). The config declares each feature named here,
  # and the server the options name: make_options refuses any other. The order
  # is of the active ones, as the constructor reads it: an option filled in
  # names its feature too.
  defp resolve_order(feature) do
    ctx = Context.new(S.jm(["opname", "load", "ctrl", S.jm([])]), ProjectName.get_root_ctx(client()))
    options = Omni.at_path(S.jm(["feature", feature]))
    server = S.jm(["name", O.walk(options, Omni.path_of("server.name")), "url", "https://order.example.test"])
    S.setprop(ctx, "options", options)
    generated = S.jm(["cache", S.jm([]), "metrics", S.jm([]), "retry", S.jm([]), "test", S.jm([])])
    S.setprop(ctx, "config", S.jm(["options", S.jm([]), "servers", S.jt([server]), "feature", generated]))
    opts = Omni.at_home(Utility.make_options(ctx))
    order = H.or_(O.option(ctx, O.derived("featureorder")), [])
    {opts, Enum.filter(order, fn name -> O.feature_option(ctx, name, "active") == true end)}
  end

  test "feature order: map form is ordered test-first" do
    {_o, order} = resolve_order(S.jm(["metrics", S.jm(["active", true]), "test", S.jm(["active", true])]))
    assert order == ["test", "metrics"]
  end

  test "feature order: array form preserves the explicit developer order" do
    {o, order} = resolve_order(S.jt([S.jm(["name", "metrics", "active", true]), S.jm(["name", "test", "active", true])]))
    assert order == ["metrics", "test"]
    assert S.getpath(o, "feature.metrics.active") == true
    assert S.getpath(o, "feature.test.active") == true
  end

  test "feature order: map form with no test orders names deterministically" do
    {_o, order} = resolve_order(S.jm(["retry", S.jm(["active", true]), "cache", S.jm(["active", true])]))
    assert order == ["cache", "retry"]
  end

  # === make_point ===

  test "make_point rejects a disallowed operation" do
    ctx = make_ctx(client(), "nope")
    {_out, err} = Utility.make_point(ctx)
    assert err.code == "point_op_allow"
  end

  test "make_point: an allow list entry may name an action: <entity>.<op>:<action>" do
    plain = H.deep(%{"method" => "GET", "parts" => ["episode", "{id}"], "select" => %{"exist" => ["id"]}})

    audio =
      H.deep(%{"method" => "GET", "parts" => ["episode", "{id}", "audio"],
        "select" => %{"exist" => ["id"], "$action" => "audio"}})

    point = fn allow, reqmatch ->
      ctx = make_ctx(client())
      op = S.getprop(ctx, "op")
      S.setprop(op, "name", "load")
      S.setprop(op, "entity", "episode")
      S.setprop(op, "input", "match")
      S.setprop(op, "points", S.jt([plain, audio]))
      own(ctx, S.jm(["allow", S.jm(["op", S.jt([allow])])]))
      S.setprop(ctx, "reqmatch", H.deep(reqmatch))
      S.setprop(ctx, "match", S.jm([]))
      {out, err} = Utility.make_point(ctx)
      if err != nil, do: err.code, else: out
    end

    a = %{"$action" => "audio", "id" => "e1"}
    r = %{"id" => "e1"}
    assert point.("episode.load:audio", a) == audio
    assert point.("episode.load:audio", r) == "point_op_allow"
    assert point.("Episode.Load:AUDIO", a) == audio
    assert point.("episode.load:video", a) == "point_op_allow"
    assert point.("episode.load", a) == audio
    assert point.("load", a) == audio
    assert point.("load", r) == plain
    assert point.("list", r) == "point_op_allow"
  end

  test "make_point: a path parameter inside a segment is one that the call must fill" do
    inside = fn last, names ->
      H.deep(%{"method" => "GET", "parts" => ["air", last],
        "args" => %{"params" => Enum.map(names, fn name -> %{"name" => name, "reqd" => true} end)},
        "select" => %{"exist" => names ++ ["key"]}})
    end

    pair = inside.("at?city={city}&country={country}", ["city", "country"])
    code = inside.("in?code={code}", ["code"])

    chosen = fn reqmatch ->
      ctx = make_ctx(client())
      op = S.getprop(ctx, "op")
      S.setprop(op, "name", "list")
      S.setprop(op, "entity", "air")
      S.setprop(op, "input", "match")
      S.setprop(op, "points", S.jt([pair, code]))
      own(ctx, S.jm(["allow", S.jm(["op", S.jt(["list"])])]))
      S.setprop(ctx, "reqmatch", H.deep(reqmatch))
      S.setprop(ctx, "match", S.jm([]))
      Utility.make_point(ctx)
    end

    assert chosen.(%{"code" => "c1"}) == {code, nil}
    assert chosen.(%{"city" => "a", "country" => "b"}) == {pair, nil}
    {_out, err} = chosen.(%{"city" => "a"})
    assert err.code == "point_no_match"
    assert String.contains?(err.msg, "(missing: country)"), err.msg
  end

  test "make_point rejects an operation with no endpoints" do
    ctx = make_ctx(client())
    S.setprop(S.getprop(ctx, "op"), "points", S.jt([]))
    {_out, err} = Utility.make_point(ctx)
    assert err.code == "point_no_points"
  end

  test "make_point returns the single point" do
    ctx = make_ctx(client())
    point = H.deep(%{"parts" => ["a"], "args" => %{"params" => []}})
    S.setprop(S.getprop(ctx, "op"), "points", S.jt([point]))
    {out, err} = Utility.make_point(ctx)
    assert err == nil
    assert out == point
  end

  test "make_point short circuits a feature supplied point" do
    ctx = make_ctx(client())
    preset = H.deep(%{"parts" => ["a"]})
    S.setprop(S.getprop(ctx, "out"), "point", preset)
    {out, err} = Utility.make_point(ctx)
    assert err == nil
    assert out == preset
  end

  test "make_point surfaces a feature supplied error" do
    ctx = make_ctx(client())
    denial = Context.make_error(ctx, "rbac_denied", "denied")
    S.setprop(S.getprop(ctx, "out"), "point", denial)
    {out, err} = Utility.make_point(ctx)
    assert out == nil
    assert err.code == "rbac_denied"
  end

  # === make_spec ===

  test "make_spec short circuits a feature supplied spec" do
    ctx = make_ctx(client())
    preset = spec_of(%{"method" => "GET"})
    S.setprop(S.getprop(ctx, "out"), "spec", preset)
    {out, err} = Utility.make_spec(ctx)
    assert err == nil
    assert out == preset
  end

  # === make_response ===

  test "make_response guards missing spec, response, result" do
    c = client()

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", nil)
    S.setprop(ctx, "response", resp(200))
    S.setprop(ctx, "result", Result.new(nil))
    {_o, err} = Utility.make_response(ctx)
    assert err.code == "response_no_spec"

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", nil)
    S.setprop(ctx, "result", Result.new(nil))
    {_o, err} = Utility.make_response(ctx)
    assert err.code == "response_no_response"

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", resp(200))
    S.setprop(ctx, "result", nil)
    {_o, err} = Utility.make_response(ctx)
    assert err.code == "response_no_result"
  end

  test "make_response 4xx sets result err and copies headers" do
    ctx = make_ctx(client())
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", resp(404, nil, H.deep(%{"x-a" => "1"})))
    S.setprop(ctx, "result", Result.new(nil))
    {_o, err} = Utility.make_response(ctx)
    assert err == nil
    result = S.getprop(ctx, "result")
    assert S.getprop(result, "err") != nil
    assert S.getprop(result, "status") == 404
    assert S.getprop(S.getprop(result, "headers"), "x-a") == "1"
    assert S.getprop(result, "ok") == false
  end

  test "make_response 2xx parses the body and marks ok" do
    ctx = make_ctx(client())
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", resp(200, H.deep(%{"v" => 1})))
    S.setprop(ctx, "result", Result.new(nil))
    {_o, err} = Utility.make_response(ctx)
    assert err == nil
    result = S.getprop(ctx, "result")
    assert S.getprop(result, "ok") == true
    assert S.getprop(S.getprop(result, "body"), "v") == 1
  end

  test "make_response records to ctrl explain" do
    ctx = make_ctx(client())
    S.setprop(S.getprop(ctx, "ctrl"), "explain", S.jm([]))
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", resp(200, H.deep(%{"v" => 2})))
    S.setprop(ctx, "result", Result.new(nil))
    Utility.make_response(ctx)
    assert S.getprop(S.getprop(S.getprop(ctx, "ctrl"), "explain"), "result") != nil
  end

  test "make_response short circuits a feature supplied response" do
    ctx = make_ctx(client())
    preset = resp(299)
    S.setprop(S.getprop(ctx, "out"), "response", preset)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "response", resp(200))
    S.setprop(ctx, "result", Result.new(nil))
    {out, err} = Utility.make_response(ctx)
    assert err == nil
    assert out == preset
  end

  # === make_result ===

  test "make_result guards missing spec and result" do
    c = client()

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", nil)
    S.setprop(ctx, "result", Result.new(nil))
    {_o, err} = Utility.make_result(ctx)
    assert err.code == "result_no_spec"

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "result", nil)
    {_o, err} = Utility.make_result(ctx)
    assert err.code == "result_no_result"
  end

  defp list_ctx(c, collector) do
    entity =
      S.jm(["_module", ProjectName.PipelineFakeEntity, "_name", "widget", "_collector", collector])

    Context.new(S.jm(["opname", "list", "entity", entity, "ctrl", S.jm([])]), ProjectName.get_root_ctx(c))
  end

  test "make_result list op wraps resdata into entities" do
    collector = S.jt([])
    ctx = list_ctx(client(), collector)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => true, "resdata" => [%{"a" => 1}, %{"a" => 2}]})))
    {result, err} = Utility.make_result(ctx)
    assert err == nil
    assert S.size(S.getprop(result, "resdata")) == 2
    assert S.size(collector) == 2
    assert S.getprop(S.getelem(collector, 0), "a") == 1
    assert S.getprop(S.getelem(collector, 1), "a") == 2
  end

  test "make_result empty list yields an empty resdata array" do
    collector = S.jt([])
    ctx = list_ctx(client(), collector)
    S.setprop(ctx, "spec", spec_of())
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => true, "resdata" => []})))
    {result, err} = Utility.make_result(ctx)
    assert err == nil
    rd = S.getprop(result, "resdata")
    assert S.islist(rd)
    assert S.size(rd) == 0
  end

  test "make_result short circuits a preset result" do
    ctx = make_ctx(client())
    preset = Result.new(H.deep(%{"ok" => true}))
    S.setprop(S.getprop(ctx, "out"), "result", preset)
    {out, err} = Utility.make_result(ctx)
    assert err == nil
    assert out == preset
  end

  # === make_request ===

  test "make_request guards a missing spec" do
    ctx = make_ctx(client())
    S.setprop(ctx, "spec", nil)
    {_o, err} = Utility.make_request(ctx)
    assert err.code == "request_no_spec"
  end

  # A Django route answers its slashless form with a relative Location. The
  # transport follows each hop, and answers a "manual" fetch with the 3xx.
  test "fetcher follows a relative redirect" do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    parent = self()
    moved = %{"/redirect/r1" => {301, "/redirect/r1/"}, "/redirect/r1/" => {308, "done"}}

    read_head = fn read_head, sock, acc ->
      if String.contains?(acc, "\r\n\r\n") do
        acc
      else
        case :gen_tcp.recv(sock, 0, 5000) do
          {:ok, data} -> read_head.(read_head, sock, acc <> data)
          _ -> acc
        end
      end
    end

    serve = fn serve, n ->
      with true <- n > 0, {:ok, sock} <- :gen_tcp.accept(listen) do
        path = Enum.at(String.split(read_head.(read_head, sock, ""), " "), 1, "")
        send(parent, {:seen, path})
        body = if path == "/redirect/r1/done", do: ~s({"id":"r1"}), else: ""

        {status, location} =
          case Map.get(moved, path) do
            {code, to} -> {code, "Location: #{to}\r\n"}
            nil -> {if(body == "", do: 404, else: 200), ""}
          end

        :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\n#{location}Content-Type: application/json\r\n" <>
          "Content-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n#{body}")
        :gen_tcp.close(sock)
        serve.(serve, n - 1)
      end
    end

    spawn(fn -> serve.(serve, 4) end)
    base = "http://127.0.0.1:#{port}"
    # A project may start cache for every client, which would answer the second.
    uncached = S.jm(["cache", S.jm(["active", false])])
    ctx = make_ctx(ProjectName.new(Omni.at_path(S.jm(["base", base, "auth", Omni.auth_off(), "feature", uncached]))), "load")
    fetchdef = fn extra -> S.jm(["method", "GET", "headers", S.jm([])] ++ extra) end

    try do
      {res, err} = Utility.fetcher(ctx, base <> "/redirect/r1", fetchdef.([]))
      assert err == nil
      assert S.getprop(res, "status") == 200
      assert S.getprop(res, "body") == ~s({"id":"r1"})
      seen = for _ <- 1..3, do: (receive do {:seen, p} -> p after 5000 -> nil end)
      assert seen == ["/redirect/r1", "/redirect/r1/", "/redirect/r1/done"]

      {manual, merr} = Utility.fetcher(ctx, base <> "/redirect/r1", fetchdef.(["redirect", "manual"]))
      assert merr == nil
      assert S.getprop(manual, "status") == 301
    after
      :gen_tcp.close(listen)
    end
  end

  # A file read whose definition the transport is given twice, as a retry and
  # a renewed token send it: each time the redirect is followed.
  test "fetcher follows the redirect of a file each time the request is sent" do
    parent = self()

    answer = fn status, headers ->
      S.jm(["status", status, "statusText", "X", "headers", S.jm(headers), "json", fn -> nil end, "body", ""])
    end

    fetch = fn url, fetchdef ->
      send(parent, {:sent, url, S.getprop(fetchdef, "redirect")})
      {if(String.ends_with?(url, "/landed"), do: answer.(200, []), else: answer.(302, ["location", "/landed"])), nil}
    end

    base = "http://again.example.test"

    ctx =
      make_ctx(
        ProjectName.new(Omni.at_path(S.jm(["base", base, "auth", Omni.auth_off(), "system", S.jm(["fetch", fetch])]))),
        "load"
      )

    fetchdef = S.jm(["method", "GET", "headers", S.jm([]), "transfer", S.jm(["direction", "read"])])

    for _ <- 1..2 do
      {res, err} = Utility.fetcher(ctx, base <> "/file", fetchdef)
      assert err == nil
      assert S.getprop(res, "status") == 200
      assert_received {:sent, "http://again.example.test/file", "manual"}
      assert_received {:sent, "http://again.example.test/landed", "manual"}
    end

    refute S.haskey(fetchdef, "redirect"), "the definition given was changed"
  end

  # A listener standing for one origin, closed with the test process. It
  # answers by `route` and tells the test what each request carried.
  defp origin(tag, route) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    parent = self()
    spawn(fn -> origin_loop(listen, tag, route, parent) end)
    port
  end

  defp origin_loop(listen, tag, route, parent) do
    with {:ok, sock} <- :gen_tcp.accept(listen) do
      [head | rest] = String.split(origin_read(sock, ""), "\r\n\r\n", parts: 2)
      [request | lines] = String.split(head, "\r\n")
      [method, path | _] = String.split(request, " ") ++ ["", ""]

      headers =
        for line <- lines, String.contains?(line, ":"), into: %{} do
          [name, value] = String.split(line, ":", parts: 2)
          {String.downcase(name), String.trim(value)}
        end

      # The body is read whole: closing on unread bytes resets the connection.
      length = String.to_integer(Map.get(headers, "content-length", "0"))
      body = origin_body(Enum.join(rest), sock, length)
      send(parent, {:req, tag, method, path, headers, body})

      {status, location, answer} =
        case route.(path) do
          {status, location} -> {status, location, if(status == 200, do: ~s({"id":"r1"}), else: "")}
          answered -> answered
        end

      moved = if location == nil, do: "", else: "Location: #{location}\r\n"

      :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\n#{moved}Content-Type: application/json\r\n" <>
        "Content-Length: #{byte_size(answer)}\r\nConnection: close\r\n\r\n#{answer}")
      :gen_tcp.close(sock)
      origin_loop(listen, tag, route, parent)
    end
  end

  defp origin_read(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> origin_read(sock, acc <> data)
        _ -> acc
      end
    end
  end

  defp origin_body(got, sock, length) do
    if byte_size(got) >= length do
      got
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> origin_body(got <> data, sock, length)
        _ -> got
      end
    end
  end

  # The API origin answers /cross and /upload with a redirect to another
  # origin, and /same with one to itself.
  defp origins do
    away = "http://127.0.0.1:#{origin(:other, fn _path -> {200, nil} end)}/landed"

    api =
      origin(:api, fn
        "/cross" -> {302, away}
        "/same" -> {302, "/landed"}
        "/upload" -> {307, away}
        _ -> {200, nil}
      end)

    "http://127.0.0.1:#{api}"
  end

  # The next request an origin was sent, as {method, path, headers, body}.
  defp sent_to(tag) do
    receive do
      {:req, ^tag, method, path, headers, body} -> {method, path, headers, body}
    after
      5000 -> nil
    end
  end

  @redirect_secret "REDIRECT-SECRET-q1w2e3r4"
  @redirect_credentials ~w(authorization cookie x-api-key private-token x-acme-auth)

  # Credentials by the fixed names, by a sensitive name, and by a registered
  # value under a plain name; x-tenant is none of these.
  defp redirect_fetchdef(method, extra \\ []) do
    headers =
      S.jm([
        "authorization", "Bearer " <> @redirect_secret,
        "cookie", "sid=1",
        "x-api-key", "K1",
        "private-token", "T1",
        "x-acme-auth", @redirect_secret,
        "x-tenant", "acme"
      ])

    S.jm(["method", method, "headers", headers] ++ extra)
  end

  # The secret is registered as a caller's is: the client's credential, or a
  # clean value where the client takes none.
  defp redirect_ctx(base, clean) do
    values = if nil == Omni.credential_id(), do: ["values", S.jt([@redirect_secret])], else: []

    options =
      Omni.bound(S.jm(["base", base, "auth", Omni.auth_off(), "clean", S.jm(["active", clean] ++ values)]),
        key: @redirect_secret
      )
    make_ctx(ProjectName.new(Omni.at_path(options)), "load")
  end

  for clean <- [true, false] do
    test "fetcher sends no credential to another origin on a redirect, clean.active #{clean}" do
      base = origins()
      {res, err} = Utility.fetcher(redirect_ctx(base, unquote(clean)), base <> "/cross", redirect_fetchdef("GET"))
      assert err == nil
      assert S.getprop(res, "status") == 200

      {"GET", "/cross", first, _} = sent_to(:api)
      assert Enum.reject(@redirect_credentials ++ ["x-tenant"], &Map.has_key?(first, &1)) == []

      {"GET", "/landed", second, _} = sent_to(:other)
      assert Enum.filter(@redirect_credentials, &Map.has_key?(second, &1)) == []
      assert second["x-tenant"] == "acme"
    end
  end

  test "fetcher keeps every header on a redirect to the same origin" do
    base = origins()
    {res, err} = Utility.fetcher(redirect_ctx(base, true), base <> "/same", redirect_fetchdef("GET"))
    assert err == nil
    assert S.getprop(res, "status") == 200

    {"GET", "/same", _, _} = sent_to(:api)
    {"GET", "/landed", kept, _} = sent_to(:api)
    assert Enum.reject(@redirect_credentials ++ ["x-tenant"], &Map.has_key?(kept, &1)) == []
  end

  for method <- ["PUT", "POST"] do
    test "fetcher does not send a #{method} body on to another origin" do
      base = origins()
      fetchdef = redirect_fetchdef(unquote(method), ["body", "payload"])
      {res, err} = Utility.fetcher(redirect_ctx(base, true), base <> "/upload", fetchdef)
      assert err == nil
      assert {unquote(method), "/upload", "payload"} == (sent_to(:api) |> Tuple.delete_at(2))
      refute_receive {:req, :other, _, _, _, _}, 300
      assert S.getprop(res, "status") == 307
    end
  end

  # A binary that is not valid UTF-8 raises in whatever serialises it, so
  # the transport hands on text, as every other target's does.
  test "fetcher keeps a response that is not valid UTF-8 as text" do
    bytes = <<"RIFF", 0, 255, 254, "wav", 195>>
    base = "http://127.0.0.1:#{origin(:api, fn _path -> {200, nil, bytes} end)}"
    ctx = make_ctx(ProjectName.new(Omni.at_path(S.jm(["base", base, "auth", Omni.auth_off()]))), "load")
    {res, err} = Utility.fetcher(ctx, base <> "/file", S.jm(["method", "GET", "headers", S.jm([])]))
    assert err == nil
    assert S.getprop(res, "unreadable") == true
    assert S.getprop(res, "body") == "RIFF\0\uFFFD\uFFFDwav\uFFFD"
  end

  # Nothing listens on port 9: a request the guard let through fails there.
  test "fetcher refuses a non-GET under the GET-only guard" do
    c = ProjectName.new(Omni.at_path(S.jm(["base", "http://127.0.0.1:9", "auth", Omni.auth_off()])))
    ctx = make_ctx(c, "create")
    url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
    fetchdef = fn method -> S.jm(["method", method, "headers", S.jm([])]) end
    prior = System.get_env("VOXGIG_GETONLY_GUARD")
    System.put_env("VOXGIG_GETONLY_GUARD", "TRUE")

    try do
      {_, refused} = Utility.fetcher(ctx, url, fetchdef.("POST"))
      assert refused.code == "fetch_getonly_block"
      assert refused.msg =~ "[GET-ONLY GUARD] blocked POST /planet/p1"
      refute refused.msg =~ "GUARDKEY01"

      {_, sent} = Utility.fetcher(ctx, url, fetchdef.("GET"))
      assert sent != nil
      refute match?(%ProjectName.Error{code: "fetch_getonly_block"}, sent)
    after
      if prior, do: System.put_env("VOXGIG_GETONLY_GUARD", prior), else: System.delete_env("VOXGIG_GETONLY_GUARD")
    end
  end

  # === an answer and its body ===

  # A transport may answer with its json alone, as the README's does.

  # An answer, what an operation and a raw request make of it, and the calls of
  # its json in two of each, without the cache and with it.
  defp answers do
    read = {true, "mock01", nil}
    none = {true, nil, nil}
    parsing = %ProjectName.PipelineJSONError{}
    cut = %RuntimeError{message: "cut off"}
    unreadable = {false, nil, "response_json_invalid"}
    unread = {false, nil, "response_body_read"}
    refused = {false, nil, "request_status"}

    [
      {"one that names no body", %{}, nil, read, read, 4, 2},
      {"a nil body", %{"body" => nil}, nil, none, none, 0, 0},
      {"a 204", %{"status" => 204}, nil, none, none, 0, 0},
      {"no length", %{"headers" => %{"Content-Length" => "0"}}, nil, none, none, 0, 0},
      {"a json that raises", %{}, parsing, unreadable, unreadable, 4, 4},
      {"a json of Erlang's own", %{}, %ErlangError{original: {:invalid_byte, ?n}}, unreadable, unreadable, 4, 4},
      {"a body that is cut off", %{}, cut, unread, unread, 4, 4},
      {"an HTTP failure", %{"status" => 500}, parsing, refused, refused, 4, 4},
      {"an HTTP failure that is cut off", %{"status" => 500}, cut, refused, refused, 4, 4},
      {"an HTTP failure that names a body", %{"status" => 500, "body" => "x"}, parsing, refused, refused, 4, 4}
    ]
  end

  defp said(%ProjectName.Error{code: code}), do: code
  defp said(err), do: err

  defp read_answers(through) do
    # A project may start retry or the cache for every client.
    feature = %{"retry" => %{"active" => false}, "cache" => %{"active" => through, "ttl" => 10_000}}

    for {name, more, raised, operation, direct, calls, cached} <- answers() do
      count = :counters.new(1, [])

      json = fn ->
        :counters.add(count, 1, 1)
        if raised, do: raise(raised), else: S.jm(["id", "mock01"])
      end

      fetch = fn _url, _fetchdef ->
        res = S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", json])
        Enum.each(more, fn {k, v} -> S.setprop(res, k, H.deep(v)) end)
        {res, nil}
      end

      given = S.jm(["base", "http://h", "auth", Omni.auth_off(), "feature", H.deep(feature), "system", S.jm(["fetch", fetch])])
      live = ProjectName.new(Omni.at_path(given))

      for _ <- 1..2 do
        ctx = make_ctx(live)
        S.setprop(ctx, "spec", request_spec())
        Utility.make_request(ctx)
        Utility.make_response(ctx)
        result = S.getprop(ctx, "result")
        body = S.getprop(result, "body")
        got = {S.getprop(result, "ok"), S.getprop(body, "id"), said(S.getprop(result, "err"))}
        assert got == operation, "#{name}: an operation gave #{inspect(got)}"

        res = ProjectName.direct(live, S.jm(["path", "b"]))
        got = {S.getprop(res, "ok"), S.getprop(S.getprop(res, "data"), "id"), said(S.getprop(res, "err"))}
        assert got == direct, "#{name}: direct gave #{inspect(got)}"
        assert S.getprop(res, "status") == Map.get(more, "status", 200), name
      end

      want = if through, do: cached, else: calls
      assert :counters.get(count, 1) == want, "#{name}: #{:counters.get(count, 1)} call(s) of json"
    end
  end

  test "an answer is read by its json unless it says it has no body" do
    read_answers(false)
  end

  test "an answer reads the same through the cache" do
    if S.getpath(ProjectName.Config.shared_config(), "feature.cache") == nil do
      IO.puts("skip: feature not present in this SDK: cache")
    else
      read_answers(true)
    end
  end

  test "make_request a transport error tuple lands on the response" do
    boom = ProjectName.Error.new("boom", "boom")
    c = util_override(client(), "fetcher", fn _c, _u, _f -> {nil, boom} end)
    ctx = make_ctx(c)
    S.setprop(ctx, "spec", request_spec())
    {response, err} = Utility.make_request(ctx)
    assert err == nil
    assert S.getprop(response, "err").code == "boom"
  end

  test "make_request a nil transport result becomes a response error" do
    c = util_override(client(), "fetcher", fn _c, _u, _f -> {nil, nil} end)
    ctx = make_ctx(c)
    S.setprop(ctx, "spec", request_spec())
    {response, err} = Utility.make_request(ctx)
    assert err == nil
    assert S.getprop(response, "err") != nil
  end

  test "make_request wraps a normal transport response" do
    c =
      util_override(client(), "fetcher", fn _c, _u, _f ->
        {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> H.deep(%{"a" => 1}) end, "body", "b"]),
         nil}
      end)

    ctx = make_ctx(c)
    S.setprop(ctx, "spec", request_spec())
    {response, err} = Utility.make_request(ctx)
    assert err == nil
    assert S.getprop(response, "status") == 200
  end

  test "make_request records the fetchdef to ctrl explain" do
    c =
      util_override(client(), "fetcher", fn _c, _u, _f ->
        {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> nil end, "body", "b"]), nil}
      end)

    ctx = make_ctx(c)
    S.setprop(S.getprop(ctx, "ctrl"), "explain", S.jm([]))
    S.setprop(ctx, "spec", request_spec())
    Utility.make_request(ctx)
    assert S.getprop(S.getprop(S.getprop(ctx, "ctrl"), "explain"), "fetchdef") != nil
  end

  test "done keeps the body size in the cleaned explain record, never a sensitive field" do
    field = "CANARY-PW-j4k8m2n6p0"
    seen = S.jm([])

    c =
      util_override(client(), "fetcher", fn _c, _u, f ->
        S.setprop(seen, "body", S.getprop(f, "body"))
        {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> nil end, "body", "b"]), nil}
      end)

    ctx = make_ctx(c)
    explain = S.jm([])
    S.setprop(S.getprop(ctx, "ctrl"), "explain", explain)
    spec = spec_of(%{"method" => "POST", "base" => "http://h", "path" => "a", "body" => %{"password" => field, "title" => "t"}})
    S.setprop(ctx, "spec", spec)
    Utility.make_request(ctx)
    S.setprop(explain, "spec", spec)
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => true})))
    Utility.done(ctx)
    sent = S.getprop(seen, "body")
    assert is_binary(sent) and String.contains?(sent, field)
    refute String.contains?(S.jsonify(explain), field)
    fetchdef = S.getprop(explain, "fetchdef")
    assert S.getprop(fetchdef, "bodySize") == byte_size(sent)
    assert S.getprop(fetchdef, "body") == nil
    assert S.getprop(fetchdef, "method") == "POST"
  end

  test "make_request a fetchdef error surfaces as a response error" do
    c = util_override(client(), "make_fetch_def", fn _ctx -> {nil, ProjectName.Error.new("fetchdef_boom", "boom")} end)
    ctx = make_ctx(c)
    S.setprop(ctx, "spec", request_spec())
    {response, err} = Utility.make_request(ctx)
    assert err == nil
    assert S.getprop(response, "err") != nil
    assert S.getprop(response, "err").code == "fetchdef_boom"
  end

  test "make_request short circuits a feature supplied request" do
    ctx = make_ctx(client())
    preset = resp(201)
    S.setprop(S.getprop(ctx, "out"), "request", preset)
    S.setprop(ctx, "spec", request_spec())
    {out, err} = Utility.make_request(ctx)
    assert err == nil
    assert out == preset
  end

  # === make_fetch_def ===

  test "make_fetch_def guards a missing spec" do
    ctx = make_ctx(client())
    S.setprop(ctx, "spec", nil)
    {_o, err} = Utility.make_fetch_def(ctx)
    assert err.code == "fetchdef_no_spec"
  end

  test "make_fetch_def serialises a hash body and inits a missing result" do
    ctx = make_ctx(client())
    S.setprop(ctx, "result", nil)
    S.setprop(ctx, "spec", spec_of(%{"method" => "POST", "base" => "http://h", "path" => "a", "body" => %{"x" => 1}}))
    {fetchdef, err} = Utility.make_fetch_def(ctx)
    assert err == nil
    assert is_binary(S.getprop(fetchdef, "body"))
    assert String.contains?(S.getprop(fetchdef, "url"), "http://h")
    assert S.getprop(ctx, "result") != nil
  end

  test "make_fetch_def sends a JSON body without indentation" do
    ctx = make_ctx(client(), "create")
    body = %{"thing" => %{"items" => [1, true, %{"box" => "a  b"}]}}
    S.setprop(ctx, "spec", spec_of(%{"method" => "POST", "base" => "http://h", "path" => "a", "body" => body}))
    {fetchdef, err} = Utility.make_fetch_def(ctx)
    assert err == nil
    assert S.getprop(fetchdef, "body") == ~s({"thing":{"items":[1,true,{"box":"a  b"}]}})

    # A string on a point that declares no JSON body goes as given.
    given = ~s({\n  "box": 1\n})
    S.setprop(S.getprop(ctx, "spec"), "body", given)
    {fetchdef, err} = Utility.make_fetch_def(ctx)
    assert err == nil
    assert S.getprop(fetchdef, "body") == given
  end

  test "make_fetch_def sends every digit of a number in a JSON body" do
    ctx = make_ctx(client(), "create")
    body = %{"n" => [1234567.89, 0.1234567890123456, 9007199254740993]}
    S.setprop(ctx, "spec", spec_of(%{"method" => "POST", "base" => "http://h", "path" => "a", "body" => body}))
    {fetchdef, err} = Utility.make_fetch_def(ctx)
    assert err == nil
    assert S.getprop(fetchdef, "body") == ~s({"n":[1234567.89,0.1234567890123456,9007199254740993]})
  end

  test "the JSON reader joins an escaped surrogate pair and reads a lone half as U+FFFD" do
    text = ~S("\ud83d\ude00 \ud83d \ude00 \ud83d\u0041 \u00e9\u2603")
    assert ProjectName.Json.parse(text) == "\u{1F600} \uFFFD \uFFFD \uFFFDA \u00E9\u2603"
  end

  # === prepare_body ===

  # The point is what the generated config holds for an update whose definition
  # declares no body.
  defp undeclared_body(data, call \\ nil) do
    ctx = make_ctx(client(), "update")
    arg = fn kind, name, orig -> [%{"name" => name, "orig" => orig, "kind" => kind}] end

    S.setprop(ctx, "op", H.deep(%{"name" => "update", "input" => "data"}))

    S.setprop(
      ctx,
      "point",
      H.deep(%{
        "method" => "PUT",
        "parts" => ["thing", "{id}", "seen"],
        "params" => ["id"],
        "args" => %{
          "params" => arg.("param", "id", "id"),
          "header" => arg.("header", "trace", "X-Trace"),
          "query" => arg.("query", "full", "full"),
          "path" => [%{"name" => "id"}]
        },
        "transform" => %{"req" => "`reqdata`", "res" => "`body`"},
        "body" => %{"kind" => "none"}
      })
    )

    S.setprop(ctx, "reqdata", H.deep(data))
    body = Utility.prepare_body(ctx)
    {body, fetched_headers(ctx, "PUT", body, call), S.getprop(Utility.prepare_params(ctx), "id")}
  end

  # The headers a request goes out with: the call's own, or else the client's.
  defp fetched_headers(ctx, method, body, call) do
    if call != nil, do: S.setprop(S.getprop(ctx, "ctrl"), "headers", H.deep(call))
    headers = call || %{"content-type" => "application/json"}
    spec = spec_of(%{"base" => "http://h", "path" => "a", "method" => method, "headers" => headers})
    S.setprop(spec, "body", body)
    S.setprop(ctx, "spec", spec)
    {fetchdef, err} = Utility.make_fetch_def(ctx)
    assert err == nil
    Map.new(H.entries(S.getprop(fetchdef, "headers")))
  end

  test "prepare_body an operation that declares no body sends its arguments without one" do
    assert undeclared_body(%{"id" => "t1", "trace" => "a1", "full" => true}) == {nil, %{}, "t1"}
  end

  test "prepare_body without a body, the content type a call passes itself stays" do
    own = %{"Content-Type" => "text/plain"}
    assert undeclared_body(%{"id" => "t1"}, own) == {nil, own, "t1"}
  end

  test "prepare_body a name beyond the arguments is sent as the body" do
    {body, headers, "t1"} = undeclared_body(%{"id" => "t1", "trace" => "a1", "note" => "n"})
    assert H.entries(body) == [{"note", "n"}]
    assert headers == %{"content-type" => "application/json"}
  end

  # === make_fetch_def ===

  defp sent_headers(method, body \\ nil, call \\ nil),
    do: fetched_headers(make_ctx(client()), method, H.deep(body), call)

  test "make_fetch_def a write or a DELETE without a body states no content type" do
    for method <- ["POST", "PUT", "PATCH", "DELETE"], do: assert(sent_headers(method) == %{}, method)
  end

  test "make_fetch_def a DELETE without a body keeps the content type its call passes" do
    own = %{"Content-Type" => "text/plain"}
    assert sent_headers("DELETE", nil, own) == own
  end

  test "make_fetch_def a DELETE with a body keeps that of the client, as a GET or a HEAD does without one" do
    assert sent_headers("DELETE", %{"x" => 1}) == %{"content-type" => "application/json"}
    assert sent_headers("GET") == %{"content-type" => "application/json"}
    assert sent_headers("HEAD") == %{"content-type" => "application/json"}
  end

  # === make_url ===

  # With no origin in the base, a path that starts with // names a host.
  test "make_url sends a followed link as written, and names no host" do
    for {base, path, url} <- [
          {"http://h", "/v1//a", "http://h/v1//a"},
          {"http://h", "//other.test/a", "http://h//other.test/a"},
          {"", "//other.test/a", "/other.test/a"}
        ] do
      ctx = make_ctx(client())
      S.setprop(ctx, "result", Result.new(S.jm([])))
      S.setprop(ctx, "spec", spec_of(%{"base" => base, "path" => path, "followed" => true}))
      assert Utility.make_url(ctx) == {url, nil}
    end
  end

  test "make_url puts the parameters after the query a path holds, and its fragment last" do
    for {path, query, want} <- [
          {"/x?page=2", %{}, "http://h/x?page=2"},
          {"/x?page=2", %{"size" => 5}, "http://h/x?page=2&size=5"},
          {"/x?page=2", %{"api_key" => "KEY01"}, "http://h/x?page=2&api_key=KEY01"},
          {"/x?page=2#top", %{"size" => 5}, "http://h/x?page=2&size=5#top"},
          {"/x?", %{"size" => 5}, "http://h/x?size=5"},
          {"/x/?next=https://a/b", %{}, "http://h/x/?next=https://a/b"},
          {"/x/{id}?user={id}", %{}, "http://h/x/u1?user=u1"},
          {"/x?user={name}", %{}, "url_param_missing"}
        ] do
      ctx = make_ctx(client())
      S.setprop(ctx, "result", Result.new(S.jm([])))

      S.setprop(
        ctx,
        "spec",
        spec_of(%{
          "base" => "http://h",
          "path" => path,
          "params" => %{"id" => "u1"},
          "query" => query,
          "authquery" => ["api_key"]
        })
      )

      {url, err} = Utility.make_url(ctx)
      assert (if err == nil, do: url, else: err.code) == want
      assert S.getpath(ctx, "result.resmatch.api_key") == nil
    end
  end

  # === make_error + done ===

  test "done returns resdata on success" do
    ctx = make_ctx(client())
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => true, "resdata" => 42})))
    assert Utility.done(ctx) == 42
  end

  test "done raises the error when not ok" do
    ctx = make_ctx(client())
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => false})))
    assert_raise ProjectName.Error, fn -> Utility.done(ctx) end
  end

  test "done cleans ctrl explain on success" do
    ctx = make_ctx(client())
    S.setprop(S.getprop(ctx, "ctrl"), "explain", H.deep(%{"result" => %{"err" => "x"}}))
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => true, "resdata" => 7})))
    assert Utility.done(ctx) == 7
  end

  test "make_error returns resdata when throw is disabled" do
    ctx = make_ctx(client())
    S.setprop(S.getprop(ctx, "ctrl"), "throw_err", false)
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => false, "resdata" => "fallback"})))
    assert Utility.make_error(ctx, nil) == "fallback"
  end

  test "make_error records to ctrl explain" do
    ctx = make_ctx(client())
    S.setprop(S.getprop(ctx, "ctrl"), "throw_err", false)
    S.setprop(S.getprop(ctx, "ctrl"), "explain", S.jm([]))
    S.setprop(ctx, "result", Result.new(H.deep(%{"ok" => false})))
    Utility.make_error(ctx, nil)
    assert S.getprop(S.getprop(S.getprop(ctx, "ctrl"), "explain"), "err") != nil
  end

  test "make_error preserves the error code" do
    ctx = make_ctx(client())

    err =
      assert_raise ProjectName.Error, fn ->
        Utility.make_error(ctx, Context.make_error(ctx, "rbac_denied", "denied"))
      end

    assert err.code == "rbac_denied"
  end

  # === feature ordering ===

  test "feature_add appends in call order" do
    c = client()
    ctx = make_ctx(c)
    S.setprop(c, "features", [])
    a = ProjectName.Feature.new()
    b = ProjectName.Feature.new()
    Utility.feature_add(ctx, a)
    Utility.feature_add(ctx, b)
    assert S.getprop(c, "features") == [a, b]
  end

  defp named_feature(name) do
    f = ProjectName.Feature.new()
    S.setprop(f, "name", name)
    f
  end

  defp feature_names(c), do: Enum.map(S.getprop(c, "features"), fn f -> S.getprop(f, "name") end)

  test "feature_add ordering before after replace" do
    c = client()
    ctx = make_ctx(c)
    S.setprop(c, "features", [])

    Utility.feature_add(ctx, named_feature("a"))
    Utility.feature_add(ctx, named_feature("b"))
    assert feature_names(c) == ["a", "b"]

    before = named_feature("z1")
    S.setprop(before, "_options", H.deep(%{"__before__" => "b"}))
    Utility.feature_add(ctx, before)
    assert feature_names(c) == ["a", "z1", "b"]

    after_ = named_feature("z2")
    S.setprop(after_, "_options", H.deep(%{"__after__" => "a"}))
    Utility.feature_add(ctx, after_)
    assert feature_names(c) == ["a", "z2", "z1", "b"]

    replace = named_feature("z3")
    S.setprop(replace, "_options", H.deep(%{"__replace__" => "z1"}))
    Utility.feature_add(ctx, replace)
    assert feature_names(c) == ["a", "z2", "z3", "b"]

    miss = named_feature("z4")
    S.setprop(miss, "_options", H.deep(%{"__before__" => "missing"}))
    Utility.feature_add(ctx, miss)
    assert feature_names(c) == ["a", "z2", "z3", "b", "z4"]
  end

  # === prepare_auth ===

  # Where this SDK's prepare_auth puts the credential. The API's own scheme
  # decides the container and the name, so the cases read them from a probe
  # run instead of assuming the authorization header. `pair` is the
  # `<scheme>=` lead-in of a cookie credential, which rides the header bag
  # under "cookie". The config is the client's, whose schemes bind the credential.
  defp auth_ctx(c, options, spec) do
    fakeclient = S.jm(["_options", Omni.at_path(H.deep(options))])

    ctx =
      Context.new(
        S.jm([
          "opname", "load",
          "client", fakeclient,
          "utility", ProjectName.get_utility(c),
          "config", ProjectName.Config.shared_config(),
          "ctrl", S.jm([])
        ]),
        nil
      )

    S.setprop(ctx, "spec", spec)
    ctx
  end

  defp auth_opts(prefix), do: H.deep(%{"auth" => %{"prefix" => prefix}})

  # The options with the credential at the option the scheme binds, and a
  # Basic password or a signing secret beside it.
  defp credential(options, key, pass \\ nil) do
    Omni.bound(options, if(pass == nil, do: [key: key], else: [key: key, pass: pass]))
  end

  defp auth_bags, do: Spec.new(H.deep(%{"headers" => %{}, "query" => %{}, "step" => "s"}))

  defp cookie_pair?(v), do: is_binary(v) and Regex.match?(~r/\A[^=;]+=K\z/, v)

  # Nil is a public API, a legitimate shape.
  defp auth_probe(options) do
    spec = auth_bags()
    Utility.prepare_auth(auth_ctx(client(), options, spec))

    Enum.find_value(["headers", "query"], fn where ->
      bag = S.getprop(spec, where)

      case S.keysof(bag) do
        [name | _] ->
          value = S.getprop(bag, name)

          pair =
            if where == "headers" and name == "cookie" and cookie_pair?(value),
              do: binary_part(value, 0, byte_size(value) - 1),
              else: ""

          %{where: where, name: name, value: value, pair: pair}

        _ ->
          nil
      end
    end)
  end

  defp auth_cred, do: auth_probe(credential(auth_opts("Bearer"), "K"))

  # The first scheme decides what goes out: a key or a token as it is, HTTP
  # Basic the user and password joined and base64-encoded (RFC 7617).
  defp primary_kind do
    found = S.getprop(ProjectName.Config.shared_config(), "schemes")
    if S.islist(found) and S.size(found) > 0, do: S.getprop(S.getelem(found, 0), "kind")
  end

  defp basic?, do: primary_kind() == "basic"

  defp sent(key), do: if(basic?(), do: Base.encode64(key <> ":"), else: key)

  # Runs prepare_auth over fresh bags, seeding the credential's slot first
  # when there is a seed, and returns what is left there.
  defp auth_placed(options, seed) do
    case auth_cred() do
      nil ->
        nil

      cred ->
        spec = auth_bags()
        if seed != nil, do: S.setprop(S.getprop(spec, cred.where), cred.name, cred.pair <> seed)
        Utility.prepare_auth(auth_ctx(client(), options, spec))
        S.getprop(S.getprop(spec, cred.where), cred.name)
    end
  end

  # Where no credential is placed, what holds the scheme's name is the caller's
  # and goes out.
  defp none_placed(options) do
    left = auth_placed(options, "stale")

    case auth_cred() do
      nil -> assert left == nil
      cred -> assert left == cred.pair <> "stale"
    end
  end

  # A first set of several schemes places each where the API declares it, and
  # takes no auth.prefix.
  @several (case ProjectName.Omni.sets() do
              [first | _] ->
                if length(ProjectName.Omni.schemes_of(first)) > 1,
                  do: "the first set of this SDK sends several schemes, each placed where the API declares it"

              _ ->
                nil
            end)

  describe "pipeline" do
    if @several, do: @describetag(skip: @several)

    test "prepare_auth guards a missing spec" do
      ctx = auth_ctx(client(), credential(auth_opts(""), "K"), nil)
      {_o, err} = Utility.prepare_auth(ctx)
      assert err.code == "auth_no_spec"
    end

    # Without this every case below could pass on the public-API path. Every
    # credential the scheme takes, a Basic password included, so something
    # lands unless the API is public.
    test "prepare_auth the probe finds the credential this sdk places" do
      any = auth_probe(credential(auth_opts("Bearer"), "K", "S"))
      assert (auth_cred() == nil) == (any == nil), "the probe missed a credential this SDK places"
      # A primary scheme that places a credential leaves no public-API path.
      if primary_kind() in ["apikey", "bearer", "basic"],
        do: assert(auth_cred() != nil, "the probe found no credential of the primary scheme")
    end

    test "prepare_auth places the credential where this api puts it" do
      case auth_cred() do
        nil ->
          assert auth_placed(credential(auth_opts("Bearer"), "K"), nil) == nil

        %{pair: pair, value: value} when pair != "" ->
          assert cookie_pair?(value), "expected a cookie pair, got #{inspect(value)}"

        # A query parameter has nowhere to put a scheme name.
        %{where: where, value: value} ->
          assert value == if(where == "query", do: "K", else: "Bearer " <> sent("K"))
      end
    end

    test "prepare_auth a raw credential goes in as is" do
      placed = auth_placed(credential(auth_opts(""), "K"), nil)

      case auth_cred() do
        nil -> assert placed == nil
        cred -> assert placed == cred.pair <> sent("K")
      end
    end

    test "prepare_auth an empty credential places none" do
      none_placed(credential(auth_opts("Bearer"), ""))
    end

    test "prepare_auth auth switched off places no credential" do
      none_placed(credential(H.deep(%{"auth" => %{"active" => false}}), "K"))
    end

    test "prepare_auth a missing credential option places none" do
      none_placed(auth_opts("Bearer"))
    end

    # A header's name has no case, the header that holds the cookies included; a
    # cookie's and a query parameter's name has one. A query argument gives way.
    test "prepare_auth replaces the caller's credential, and what a call passes stays" do
      with %{} = cred <- auth_cred() do
        where = if cred.pair != "", do: "cookie", else: String.replace(cred.where, "headers", "header")
        name = if where == "cookie", do: String.trim_trailing(cred.pair, "="), else: cred.name
        upper = String.upcase(name)
        other = if upper == name, do: String.downcase(name), else: upper

        bag = fn key, own ->
          case where do
            "query" -> S.jm(["other", "1", other, "2", name, own])
            "cookie" -> S.jm([key, "other=1; " <> other <> "=2; " <> name <> "=" <> own])
            _ -> S.jm(["x-other", "1", key, own])
          end
        end

        seeded = fn -> bag.(if(where == "cookie", do: "Cookie", else: other), "stale") end
        replaced = bag.(if(where == "cookie", do: "cookie", else: name), sent("K"))

        for passes <- [false, true] do
          spec = auth_bags()
          S.setprop(spec, cred.where, seeded.())
          ctx = auth_ctx(client(), credential(auth_opts(""), "K"), spec)
          S.setprop(ctx, "point", S.jm(["args", S.jm([where, S.jt([S.jm(["name", "own", "orig", name])])])]))
          if passes, do: S.setprop(ctx, "reqmatch", S.jm(["own", "stale"]))
          Utility.prepare_auth(ctx)
          wanted = if passes and where != "query", do: seeded.(), else: replaced
          assert Map.new(H.entries(S.getprop(spec, cred.where))) == Map.new(H.entries(wanted))
        end
      end
    end

    # HTTP Basic joins the user with a password, which may be empty (RFC 7617).
    test "prepare_auth HTTP Basic sends the user with a blank password" do
      case auth_cred() do
        %{where: "headers", pair: ""} ->
          if basic?() do
            basic = H.deep(%{"auth" => %{"prefix" => "Basic"}})
            placed = fn key, pass, seed -> auth_placed(credential(basic, key, pass), seed) end
            assert placed.("K", "S", nil) == "Basic " <> Base.encode64("K:S")
            assert placed.("K", nil, nil) == "Basic " <> Base.encode64("K:")
            assert placed.("K", "", nil) == "Basic " <> Base.encode64("K:")
            assert placed.("", "S", "stale") == "stale"
          end

        _ ->
          refute basic?(), "a Basic SDK's probe found no credential in the header"
      end
    end
  end

  # Each scheme a set sends alone, placing a credential, reads it from the
  # options its slots bind: a key or a token as it is, a Basic user and
  # password encoded as a pair. Auth off sends none.
  test "prepare_auth each scheme sends what its slots bind" do
    found = S.getprop(ProjectName.Config.shared_config(), "sets")
    sets = if S.islist(found), do: for(i <- 0..(S.size(found) - 1)//1, do: S.getelem(found, i)), else: []
    where = fn auth -> H.str_or(if(S.ismap(auth), do: S.getprop(auth, "in")), "header") end

    first = fn bag ->
      case S.keysof(bag) do
        [key | _] -> S.getprop(bag, key)
        _ -> nil
      end
    end

    placed = fn opts ->
      ctx = make_ctx(ProjectName.test(nil, Omni.at_path(opts)), "load")
      spec = auth_bags()
      S.setprop(ctx, "spec", spec)
      Utility.prepare_auth(ctx)
      first.(S.getprop(spec, "headers")) || first.(S.getprop(spec, "query"))
    end

    checked =
      for set <- sets,
          [scheme] <- [Omni.schemes_of(set)],
          S.getprop(scheme, "kind") in ["apikey", "bearer", "basic"] do
        kind = S.getprop(scheme, "kind")
        auth = S.getprop(scheme, "auth")
        opts = credential(S.jm(["auth", S.jm(["scheme", S.getprop(set, "name")])]), "BOUND01", "PASS01")
        got = placed.(opts)

        raw = if kind == "basic", do: Base.encode64("BOUND01:PASS01"), else: "BOUND01"
        text = fn key -> H.str_or(if(S.ismap(auth), do: S.getprop(auth, key)), "") end

        want =
          case where.(auth) do
            "query" -> raw
            "cookie" -> text.("name") <> "=" <> raw
            _ -> if text.("prefix") == "", do: raw, else: text.("prefix") <> " " <> raw
          end

        assert got == want, "the #{kind} scheme '#{S.getprop(scheme, "name")}' placed #{inspect(got)}"
        off = S.clone(opts)
        S.setpath(off, Omni.id_home("auth.active"), false)
        assert placed.(off) == nil, "the #{kind} scheme '#{S.getprop(scheme, "name")}' placed a credential with auth off"
        IO.puts("credential: #{kind} through #{Enum.join(Omni.slot_ids(scheme), ", ")}, none with auth off")
        kind
      end

    IO.puts("prepare_auth: #{length(checked)} scheme(s) send what their slots bind")
  end

  # === result helpers ===

  test "result_headers with non-map headers yields an empty map" do
    ctx = make_ctx(client())
    S.setprop(ctx, "response", Response.new(S.jm(["status", 200])))
    S.setprop(ctx, "result", Result.new(nil))
    Utility.result_headers(ctx)
    hdrs = S.getprop(S.getprop(ctx, "result"), "headers")
    assert S.ismap(hdrs)
    assert S.size(hdrs) == 0
  end

  test "result_body skips parsing when the body is nil" do
    ctx = make_ctx(client())
    S.setprop(ctx, "response", Response.new(S.jm(["status", 200, "json", fn -> H.deep(%{"a" => 1}) end, "body", nil])))
    S.setprop(ctx, "result", Result.new(nil))
    Utility.result_body(ctx)
    assert S.getprop(S.getprop(ctx, "result"), "body") == nil
  end

  test "result_body reads Elixir's own maps and lists off an answer's json" do
    ctx = make_ctx(client())
    own = %{"id" => "e1", "tags" => [%{"n" => 1}]}
    S.setprop(ctx, "response", Response.new(S.jm(["status", 200, "json", fn -> own end])))
    S.setprop(ctx, "result", Result.new(nil))
    Utility.result_body(ctx)
    body = S.getprop(S.getprop(ctx, "result"), "body")
    assert {S.getprop(body, "id"), S.getpath(body, "tags.0.n")} == {"e1", 1}
  end

  test "result_body reads a file point's JSON error past a byte-order mark" do
    ctx = make_ctx(client())
    S.setprop(ctx, "point", H.deep(%{"response" => %{"kind" => "raw", "binary" => true}}))
    S.setprop(ctx, "response", Response.new(S.jm(["status", 422, "stream", ["\uFEFF" <> ~s({"id":"e1"})]])))
    S.setprop(ctx, "result", Result.new(S.jm(["status", 422])))
    Utility.result_body(ctx)
    assert S.getprop(S.getprop(S.getprop(ctx, "result"), "body"), "id") == "e1"
  end

  # === a transform that is one path ===

  # Its keys in sorted order, which is that of a cleaned copy.
  defp path_record, do: S.jm(["id", "item0", "many", S.jt([1, S.jm(["deep", 2.5])]), "none", nil])

  defp path_change(record) do
    S.setprop(S.getelem(S.getprop(record, "many"), 1), "deep", "changed")
    S.setprop(record, "id", "changed")
  end

  defp path_shown(data), do: S.jsonify(data, S.jm(["indent", 0]))

  # Gives each operation an endpoint of the test's own. Its hooks are the
  # test's alone, so no feature of the project takes a part.
  defp path_client(given) do
    off = fn -> S.jm(["active", false]) end
    parent = self()
    hook = fn name -> Keyword.get(given, name, fn _ctx -> nil end) end
    asked = Keyword.get(given, :asked, fn _url, _fetchdef -> nil end)

    fetch = fn url, fetchdef ->
      asked.(url, fetchdef)
      send(parent, {:sent, S.getprop(fetchdef, "body")})
      json = fn -> S.jm(["items", path_record()]) end
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", json]), nil}
    end

    point = fn ctx ->
      load = S.getprop(S.getprop(ctx, "op"), "name") == "load"

      S.setprop(S.getprop(ctx, "out"), "point", S.jm([
        "method", if(load, do: "GET", else: "POST"),
        "parts", S.jt(Keyword.get(given, :parts, ["a"])),
        "params", S.jt([]),
        "args", H.deep(Keyword.get(given, :args, %{})),
        "transform", S.jm(["req", "`reqdata`", "res", Keyword.get(given, :res, "`body.items`")])
      ]))
    end

    sdk =
      ProjectName.new(Omni.at_path(S.jm([
        "base", "http://path.test",
        "auth", Omni.auth_off(),
        "clean", S.jm(["active", Keyword.get(given, :clean, true)]),
        "feature", Keyword.get(given, :on, S.jm(["cache", off.(), "retry", off.()])),
        "system", S.jm(["fetch", fetch])
      ])))

    S.setprop(sdk, "features", [
      S.jm(["name", "driver", "active", true, "PrePoint", point,
            "PreSpec", hook.(:spec), "PreRequest", hook.(:request), "PreDone", hook.(:done)])
    ])

    sdk
  end

  # The operation on the first entity that has it, whose match may be given:
  # that entity, or nil.
  defp path_run(sdk, opname, arg, ctrl \\ nil, match \\ nil) do
    entities = S.getprop(ProjectName.Config.shared_config(), "entity")

    Enum.find_value(S.keysof(entities), fn ename ->
      if S.getpath(entities, ename <> ".op." <> opname) != nil do
        ent = Omni.entity(sdk, ename)
        S.getprop(ent, "_module").match_set(ent, match)
        apply(S.getprop(ent, "_module"), String.to_atom(opname), [ent, arg, ctrl])
      end
    end)
  end

  defp path_data(ent), do: S.getprop(ent, "_module").data_get(ent)

  defp path_each(opnames, check) do
    if not Enum.any?(Enum.map(opnames, check)),
      do: IO.puts("SKIP one path: no entity in this SDK has any of #{Enum.join(opnames, ", ")}")
  end

  # The record outlives the call's scope, and the rest of the answer does not.
  test "one path: an entity holds the record itself, and hands out copies" do
    parent = self()
    held? = fn {:vmap, id} -> :ets.member(:vox_struct_heap, id) end

    path_each(["load", "create", "update", "patch", "remove"], fn opname ->
      done = fn ctx -> send(parent, {:body, S.getpath(ctx, "result.body"), S.getpath(ctx, "result.body.items")}) end
      ent = path_run(path_client(done: done), opname, S.jm([]))

      if ent != nil do
        assert_received {:body, body, record}
        assert S.getprop(ent, "_data") == record, opname <> ": the record was copied"
        assert {held?.(record), held?.(body)} == {true, false}, opname
        path_change(path_data(ent))

        assert path_shown(path_data(ent)) == path_shown(path_record()),
               opname <> ": a change to what data_get gave reached the entity"
      end
    end)
  end

  # What a path that leads nowhere gives, and a stored null, is what transform
  # gives.
  test "one path: one that leads nowhere gives nothing, and a map is shaped" do
    parent = self()

    path_each(["load"], fn opname ->
      Enum.all?(
        [
          {"`body.nope`", "null"},
          {"`body.items.none`", "null"},
          {"`body.items.many.0`", "1"},
          {"`body.items.id`", ~s("item0")},
          {S.jm(["name", "`body.items.id`"]), ~s({"name":"item0"})}
        ],
        fn {form, want} ->
          done = fn ctx -> send(parent, {:resdata, path_shown(S.getpath(ctx, "result.resdata"))}) end

          if path_run(path_client(res: form, done: done), opname, nil) != nil do
            assert_received {:resdata, seen}
            assert seen == want, path_shown(form)
          end
        end
      )
    end)
  end

  test "one path: a body is a copy, which a hook may write into" do
    path_each(["create", "update", "patch"], fn opname ->
      writes = :counters.new(1, [])
      request = fn ctx -> if :counters.get(writes, 1) == 1, do: path_change(S.getpath(ctx, "spec.body")) end
      sdk = path_client(request: request)
      data = path_record()

      if path_run(sdk, opname, data) != nil do
        :counters.add(writes, 1, 1)
        path_run(sdk, opname, data)
        assert path_shown(data) == path_shown(path_record()), opname <> ": a hook changed the data of the caller"
        assert_received {:sent, first}
        assert_received {:sent, second}
        assert first == ~s({"id":"item0","many":[1,{"deep":2.5}],"none":null}), opname
        assert second == ~s({"id":"changed","many":[1,{"deep":"changed"}],"none":null}), opname
      end
    end)
  end

  test "one path: an explain record holds data of its own, with clean off too" do
    path_each(["load"], fn opname ->
      Enum.all?([true, false], fn clean ->
        explain = S.jm([])
        ent = path_run(path_client(clean: clean), opname, nil, S.jm(["explain", explain]))

        if ent != nil do
          for path <- ["result.body.items", "result.resdata"] do
            data = S.getpath(explain, path)
            assert path_shown(data) == path_shown(path_record()), "clean #{clean}: #{path}"
            path_change(data)
          end

          assert path_shown(path_data(ent)) == path_shown(path_record()),
                 "clean #{clean}: a change to the record reached the entity"
        end
      end)
    end)
  end

  # The cache then needs no reading of its own for a miss.
  test "an answer of the SDK's own transport holds what it read of its text" do
    base = "http://127.0.0.1:#{origin(:read, fn _path -> {200, nil} end)}"
    off = fn -> S.jm(["active", false]) end
    given = S.jm(["base", base, "auth", Omni.auth_off(), "feature", S.jm(["cache", off.(), "retry", off.()])])
    ctx = make_ctx(ProjectName.new(Omni.at_path(given)))
    {res, nil} = Utility.fetcher(ctx, base <> "/r1", S.jm(["method", "GET", "headers", S.jm([])]))
    assert ProjectName.Media.unread_text?(res), "the text is to be read again"
    assert path_shown(S.getprop(res, "json").()) == ~s({"id":"r1"})
    refute ProjectName.Media.unread_text?(res), "a value that was taken may have changed"
  end

  # === an event stream where the model gives JSON ===

  @event_type "text/event-stream"
  @event_text "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"

  # What a supplied fetch makes of this answer.
  defp event_answer(text, given \\ []) do
    status = Keyword.get(given, :status, 200)
    json = given[:json]

    S.jm([
      "status", status,
      "statusText", if(status < 400, do: "OK", else: "ERR"),
      "headers", S.jm(["content-type", Keyword.get(given, :type, @event_type)]),
      "json", fn -> json end,
      "body", text,
      "unreadable", json == nil and text != ""
    ])
  end

  # The same body as a stream, beside how many chunks were read and how often
  # it was let go.
  defp event_chunks(chunks) do
    seen = :counters.new(2, [])

    body =
      Stream.resource(
        fn -> chunks end,
        fn
          [] ->
            {:halt, []}

          [chunk | rest] ->
            :counters.add(seen, 1, 1)
            {[chunk], rest}
        end,
        fn _ -> :counters.add(seen, 2, 1) end
      )

    answer = S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", @event_type]), "stream", body])
    {answer, fn -> {:counters.get(seen, 1), :counters.get(seen, 2)} end}
  end

  defp event_client(answer, extra \\ []) do
    fetch = fn _url, _fetchdef -> {answer, nil} end
    given = ["base", "http://events.test", "auth", Omni.auth_off(), "system", S.jm(["fetch", fetch])]
    ProjectName.new(Omni.at_path(S.jm(given ++ extra)))
  end

  # One operation through the pipeline's own steps, whose request is answered
  # so.
  defp event_call(opname, answer, extra \\ []) do
    ctx = make_ctx(event_client(answer, extra), opname)
    S.setprop(ctx, "op", ProjectName.Operation.new(S.jm(["name", opname])))

    S.setprop(ctx, "point", H.deep(%{
      "response" => %{"kind" => "json", "media" => "application/json"},
      "transform" => %{"res" => "`body.item`"}
    }))

    S.setprop(ctx, "spec", request_spec())
    {_response, nil} = Utility.make_request(ctx)
    {_response, nil} = Utility.make_response(ctx)
    {result, nil} = Utility.make_result(ctx)
    {ctx, result}
  end

  defp event_bound, do: ["limit", S.jm(["buffer", 64])]

  defp record_text(record), do: {S.size(record), S.getprop(record, "$body")}

  test "event stream: its text is the record, which no response transform reads" do
    for opname <- ["load", "create", "update", "patch", "remove"] do
      {_ctx, result} = event_call(opname, event_answer(@event_text))
      assert S.getprop(result, "ok") == true
      assert S.getprop(result, "text") == @event_text
      assert record_text(S.getprop(result, "resdata")) == {1, @event_text}
    end
  end

  test "event stream: its type counts in any case, and with parameters" do
    for type <- [@event_type <> "; charset=utf-8", "TEXT/Event-Stream", @event_type <> ";x=y"] do
      {_ctx, result} = event_call("create", event_answer(@event_text, type: type))
      assert record_text(S.getprop(result, "resdata")) == {1, @event_text}
    end
  end

  test "event stream: an empty one is an empty text, and a 204 has none" do
    {_ctx, empty} = event_call("load", event_answer(""))
    assert S.getprop(empty, "ok") == true
    assert record_text(S.getprop(empty, "resdata")) == {1, ""}

    {_ctx, none} = event_call("load", event_answer("", status: 204))
    assert S.getprop(none, "ok") == true
    assert S.getprop(none, "resdata") == nil
  end

  # A server may send plain JSON under this type, which has always given its
  # record.
  test "event stream: a body that is one JSON value is its record, not a text" do
    json = H.deep(%{"item" => %{"id" => "e1"}})
    {_ctx, result} = event_call("load", event_answer(~s({"item": {"id": "e1"}}), json: json))
    record = S.getprop(result, "resdata")
    assert {S.size(record), S.getprop(record, "id")} == {1, "e1"}
  end

  test "event stream: a stream a transport hands over is read once, and let go past the bound" do
    {two, _seen} = event_chunks(["data: one\n\n", "data: two\n\n"])
    {_ctx, result} = event_call("load", two)
    assert record_text(S.getprop(result, "resdata")) == {1, "data: one\n\ndata: two\n\n"}

    {one, _seen} = event_chunks([~s({"item": {"id":), ~s( "e1"}})])
    {_ctx, result} = event_call("load", one)
    assert S.getprop(S.getprop(result, "resdata"), "id") == "e1"

    {word, _seen} = event_chunks(["true: one\n\n"])
    {_ctx, result} = event_call("load", word)
    assert record_text(S.getprop(result, "resdata")) == {1, "true: one\n\n"}

    {long, seen} = event_chunks(List.duplicate(String.duplicate("x", 40), 3))
    {_ctx, result} = event_call("load", long, event_bound())
    assert S.getprop(result, "err").code == "response_too_large"
    assert seen.() == {2, 1}, "a refused stream was read on, or not let go"
  end

  test "event stream: a list, another type and a failed status keep their errors" do
    for {opname, status, type, code} <- [
          {"list", 200, @event_type, "response_content_type"},
          {"load", 200, "text/html", "response_content_type"},
          {"load", 200, "text/plain", "response_content_type"},
          {"load", 401, @event_type, "request_status"}
        ] do
      {_ctx, result} = event_call(opname, event_answer(@event_text, status: status, type: type))
      err = S.getprop(result, "err")
      assert S.getprop(result, "ok") == false
      assert err.code == code
      assert String.contains?(err.msg, "body: event: ping"), err.msg
    end
  end

  test "event stream: it is held to limit.buffer" do
    text = String.duplicate("x", 64)
    {_ctx, kept} = event_call("load", event_answer(text), event_bound())
    assert record_text(S.getprop(kept, "resdata")) == {1, text}

    {_ctx, refused} = event_call("load", event_answer(text <> "x"), event_bound())
    assert S.getprop(refused, "err").code == "response_too_large"
  end

  # A server that sends one answer and, unless it closes at once, waits for its
  # client to go: its base URL, and whether the client went. The body follows
  # its head, since :httpc keeps what comes with a head until more does.
  defp held_open(head, sent, closes \\ false) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    {parent, tag} = {self(), make_ref()}

    spawn(fn ->
      {:ok, sock} = :gen_tcp.accept(listen)
      [asked | _] = String.split(origin_read(sock, ""), " ")
      :gen_tcp.send(sock, "HTTP/1.1 200 X\r\nX-Asked: " <> asked <> "\r\n" <> head <> "\r\n")
      Process.sleep(50)
      :gen_tcp.send(sock, sent)
      send(parent, {tag, :sent})
      if closes, do: :gen_tcp.close(sock), else: send(parent, {tag, :gen_tcp.recv(sock, 0, 5000)})
    end)

    left = fn ->
      receive do
        {^tag, {_, said}} -> said == :closed
      after
        7000 -> false
      end
    end

    {"http://127.0.0.1:#{port}", tag, left}
  end

  # A live client that asks once and keeps no answer.
  defp plain(base, extra \\ []) do
    off = S.jm(["cache", S.jm(["active", false]), "retry", S.jm(["active", false])])
    ProjectName.new(Omni.at_path(S.jm(["base", base, "auth", Omni.auth_off(), "feature", off] ++ extra)))
  end

  # One request over the SDK's own transport, whose text is held to 64 bytes.
  defp text_call(base, kind) do
    ctx = make_ctx(plain(base, event_bound()))
    S.setprop(ctx, "point", H.deep(%{"response" => %{"kind" => kind}}))
    {ctx, Utility.fetcher(ctx, base, S.jm(["method", "GET", "headers", S.jm([])]))}
  end

  # The server sends one byte past the bound, or a longer length alone.
  test "a text past limit.buffer is let go before its server ends it" do
    long = String.duplicate("x", 65)
    packed = :zlib.gzip(long)

    forms = [
      {"no length", "", long},
      {"chunks", "Transfer-Encoding: chunked\r\n", "41\r\n" <> long <> "\r\n"},
      {"a longer length", "Content-Length: 65\r\n", ""},
      {"gzip", "Content-Encoding: gzip\r\nContent-Length: #{byte_size(packed) + 1}\r\n", packed}
    ]

    for {type, kind} <- [{@event_type, "json"}, {"text/vtt", "raw"}], {form, head, sent} <- forms do
      {base, _tag, left} = held_open("Content-Type: " <> type <> "\r\n" <> head, sent)
      {ctx, {res, nil}} = text_call(base, kind)
      {:error, err} = ProjectName.ResultBody.read_text(ctx, Response.new(res))
      assert {kind, form, err.code, left.()} == {kind, form, "response_too_large", true}
    end

    refute_received {:http, _}
  end

  test "a text that fits limit.buffer arrives whole, plain or encoded" do
    fits = String.duplicate("y", 64)
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    unwrapped = IO.iodata_to_binary(:zlib.deflate(z, fits, :finish))
    :zlib.close(z)

    for {encoding, sent} <- [
          {"identity", fits},
          {"gzip", :zlib.gzip(fits)},
          {"deflate", :zlib.compress(fits)},
          {"deflate", unwrapped}
        ] do
      head = "Content-Type: text/vtt\r\nContent-Encoding: #{encoding}\r\nContent-Length: #{byte_size(sent)}\r\n"
      {base, _tag, _left} = held_open(head, sent)
      {ctx, {res, nil}} = text_call(base, "raw")
      assert ProjectName.ResultBody.read_text(ctx, Response.new(res)) == {:ok, fits}
    end
  end

  # How a connection ends: the header that says where the body ends, what is
  # sent of it, and whether that is all.
  defp endings(text) do
    half = fn all -> binary_part(all, 0, div(byte_size(all), 2)) end
    {gzip, deflate} = {:zlib.gzip(text), :zlib.compress(text)}
    chunk = Integer.to_string(byte_size(text), 16) <> "\r\n" <> text <> "\r\n"
    {length, chunked} = {"Content-Length: #{byte_size(text)}", "Transfer-Encoding: chunked"}

    [
      {"at its length", length, text, true},
      {"at its last chunk", chunked, chunk <> "0\r\n\r\n", true},
      {"with its gzip data", "Content-Encoding: gzip", gzip, true},
      {"with its deflate data", "Content-Encoding: deflate", deflate, true},
      {"short of its length", length, half.(text), false},
      {"between two chunks", chunked, chunk, false},
      {"inside a chunk", chunked, half.(chunk), false},
      {"inside its gzip data", "Content-Encoding: gzip", half.(gzip), false},
      {"inside its deflate data", "Content-Encoding: deflate", half.(deflate), false}
    ]
  end

  test "an answer that breaks off is an error" do
    title = String.duplicate("one ", 100)
    lines = String.duplicate("data: one\n\n", 40)
    json = ~s({"id": "mock01", "title": "#{title}"})

    kinds = [
      {"application/json", "json", json, "title", title},
      {@event_type, "json", lines, "$body", lines},
      {"text/csv", "raw", lines, "$body", lines}
    ]

    codec = S.getprop(ProjectName.get_utility(plain("http://h")), "codec")

    # Only an SDK with an operation that answers a text carries its reader.
    for {type, kind, text, key, value} <- kinds, kind == "json" or S.getprop(codec, kind) != nil,
        {form, head, sent, whole} <- endings(text) do
      serve = fn ->
        {base, _tag, _left} =
          held_open("Content-Type: #{type}\r\n#{head}\r\nConnection: close\r\n", sent, true)

        base
      end

      base = serve.()
      ctx = make_ctx(plain(base))
      S.setprop(ctx, "point", H.deep(%{"response" => %{"kind" => kind}}))
      S.setprop(ctx, "spec", spec_of(%{"base" => base, "path" => "a", "method" => "GET"}))
      {_response, nil} = Utility.make_request(ctx)
      raised = elem(Utility.make_response(ctx), 1)
      result = S.getprop(ctx, "result")
      err = S.getprop(result, "err") || raised
      assert {type, form, err == nil} == {type, form, whole}, inspect(err)

      if whole do
        assert S.getprop(S.getprop(result, "body"), key) == value
      else
        res = ProjectName.direct(plain(serve.()), S.jm(["path", "a"]))
        assert {type, form, S.getprop(res, "ok"), S.getprop(res, "err") == nil} == {type, form, false, false}
      end
    end
  end

  # A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  test "a direct request goes out under its own method" do
    ask = fn base, method ->
      allow = S.jm(["method", S.jt(["HEAD", "OPTIONS", "PURGE"])])
      ProjectName.direct(plain(base, ["allow", allow]), S.jm(["path", "a", "method", method]))
    end

    head = "Content-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n"

    for {method, body, id} <- [{"HEAD", "", nil}, {"OPTIONS", ~s({"id":"e1"}), "e1"}] do
      {base, _tag, _left} = held_open(head, body, true)
      res = ask.(base, method)
      assert {method, S.getprop(res, "ok"), S.getprop(res, "err")} == {method, true, nil}
      assert S.getprop(S.getprop(res, "headers"), "x-asked") == method
      assert S.getprop(S.getprop(res, "data"), "id") == id
    end

    # Erlang's client knows no PURGE, and the SDK allows no TRACE here.
    for {method, code, named} <- [{"PURGE", "fetch_invalid", "PURGE"}, {"TRACE", "spec_method_allow", "HEAD,OPTIONS,PURGE"}] do
      err = S.getprop(ask.("http://127.0.0.1", method), "err")
      assert {err.code, String.contains?(err.msg, named)} == {code, true}, inspect(err.msg)
    end
  end

  # As a supplied transport's body may.
  test "a text whose read fails is a failed read, or a cancelled call" do
    for {code, cancel} <- [{"response_body_read", false}, {"request_aborted", true}] do
      cancelled = :counters.new(1, [])

      body =
        Stream.resource(fn -> nil end, fn _ ->
          if cancel, do: :counters.add(cancelled, 1, 1)
          raise File.Error, reason: :epipe, action: "read", path: "the connection"
        end, fn _ -> nil end)

      ctx = make_ctx(plain("http://h"))
      S.setprop(S.getprop(ctx, "ctrl"), "signal", fn -> :counters.get(cancelled, 1) == 1 end)
      response = Response.new(S.jm(["status", 200, "headers", S.jm([]), "stream", body]))
      {:error, err} = ProjectName.ResultBody.read_text(ctx, response)
      assert {err.code, match?(%File.Error{}, err.cause)} == {code, not cancel}
    end
  end

  test "a caller that dies on a call ends its request" do
    {base, tag, left} = held_open("Content-Type: application/json\r\nContent-Length: 99\r\n", ~s({"id":))
    caller = spawn(fn -> text_call(base, "json") end)
    assert_receive {^tag, :sent}, 5000
    Process.sleep(200)
    Process.exit(caller, :kill)
    assert left.()
  end

  test "event stream: a cleaned copy masks a secret in it, and calls it no file" do
    secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
    clean = S.jm(["values", S.jt([secret]), "mask", "[redacted]"])
    {ctx, result} = event_call("load", event_answer("data: " <> secret <> "\n\n"), ["clean", clean])
    assert record_text(Utility.clean(ctx, S.getprop(result, "body"))) == {1, "data: [redacted]\n\n"}
  end

  test "event stream: only a JSON failure of a transport falls back to its text" do
    for {failure, want} <- [
          {%ProjectName.PipelineJSONError{}, ""},
          {%File.Error{reason: :epipe, action: "read", path: "the connection"}, "response_body_read"},
          {ProjectName.Error.new("boom", "boom"), "boom"}
        ] do
      answer = S.setprop(event_answer(""), "json", fn -> raise failure end)
      {_ctx, result} = event_call("load", answer)
      err = S.getprop(result, "err")
      seen = if err != nil, do: err.code, else: S.getprop(S.getprop(result, "resdata"), "$body")
      assert {failure.__struct__, seen} == {failure.__struct__, want}
    end
  end

  test "event stream: direct answers its text as the data" do
    answered = fn answer ->
      ProjectName.direct(
        event_client(answer),
        S.jm(["method", "POST", "path", "/thing", "body", S.jm(["stream", true])])
      )
    end

    for text <- [@event_text, ""] do
      res = answered.(event_answer(text, type: @event_type <> "; charset=utf-8"))
      assert S.getprop(res, "ok") == true
      assert S.getprop(res, "data") == text
      assert S.getprop(res, "text") == text
      assert S.getprop(res, "err") == nil
    end

    res = answered.(event_answer(~s({"id": "e1"}), json: S.jm(["id", "e1"])))
    assert S.getprop(S.getprop(res, "data"), "id") == "e1"

    for {status, type, said} <- [
          {200, "text/html", "expected JSON, got text/html"},
          {401, @event_type, "request: 401: ERR"}
        ] do
      res = answered.(event_answer(@event_text, status: status, type: type))
      assert S.getprop(res, "ok") == false
      assert ProjectName.Error.status(S.getprop(res, "err")) == status
      assert String.contains?(S.getprop(res, "err").msg, said), S.getprop(res, "err").msg
    end
  end

  test "a failed GraphQL request gives the code of the kind its server names" do
    for {first, code, missing} <- [
          {["type", "NOT_FOUND", "message", "No such thing"], "request_notfound", true},
          {["extensions", S.jm(["code", "THROTTLED"]), "message", "Too fast"], "request_ratelimit", false},
          {["message", "No kind"], "request_graphql", false}
        ] do
      error = S.jm(first)
      answer = event_answer("{}", type: "application/json", json: S.jm(["errors", S.jt([error])]))
      res = ProjectName.graphql(event_client(answer), "query { a }")
      err = S.getprop(res, "err")
      assert S.getprop(res, "ok") == false
      assert {err.code, ProjectName.Error.status(err), ProjectName.Error.not_found?(err)} == {code, 200, missing}
      assert err.msg == "ProjectNameSDK: graphql: " <> S.getprop(error, "message")
    end
  end

  # === direct ===

  test "direct lets go of a body it does not read, once" do
    released = :counters.new(1, [])

    answer = fn status, json? ->
      a = S.jm(["status", status, "statusText", "OK", "headers", S.jm([]),
                "cancel", fn -> :counters.add(released, 1, 1) end])

      if json?, do: S.setprop(a, "json", fn -> H.deep(%{"ok" => true}) end)
      a
    end

    let_go = fn reply ->
      :counters.put(released, 1, 0)
      c = util_override(client(), "fetcher", fn _c, _u, _f -> reply.() end)
      ProjectName.direct(c, S.jm(["path", "/ping"]))
      :counters.get(released, 1)
    end

    beside = let_go.(fn -> {answer.(500, true), ProjectName.Error.new("boom", "boom")} end)
    no_content = let_go.(fn -> {answer.(204, true), nil} end)
    no_json = let_go.(fn -> {answer.(200, false), nil} end)
    null_body = let_go.(fn -> {S.setprop(answer.(200, true), "body", nil), nil} end)
    read = let_go.(fn -> {answer.(200, true), nil} end)

    assert "beside an error #{beside}, 204 #{no_content}, no json #{no_json}, " <>
             "a null body #{null_body}, read #{read}" ==
             "beside an error 1, 204 1, no json 1, a null body 1, read 0"
  end

  test "make_response lets go of an unread answer to a failed call, once" do
    released = :counters.new(1, [])

    let_go = fn answer, point ->
      :counters.put(released, 1, 0)
      S.setprop(answer, "cancel", fn -> :counters.add(released, 1, 1) end)
      c = util_override(client(), "fetcher", fn _c, _u, _f -> {answer, nil} end)
      ctx = make_ctx(c)
      S.setprop(ctx, "spec", request_spec())
      Utility.make_request(ctx)
      if point != nil, do: S.setprop(ctx, "point", point)
      Utility.make_response(ctx)
      assert S.getprop(S.getprop(ctx, "result"), "err") != nil
      :counters.get(released, 1)
    end

    own =
      let_go.(S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]),
                    "err", ProjectName.Error.new("own", "own")]),
              S.jm(["response", S.jm(["kind", "raw"])]))

    failed = let_go.(S.jm(["status", 503, "statusText", "ERR", "headers", S.jm([])]), nil)

    read =
      let_go.(S.jm(["status", 503, "statusText", "ERR", "headers", S.jm([]), "body", "not-used",
                    "json", fn -> S.jm([]) end]), nil)

    assert "its own error #{own}, a failed status #{failed}, read by its json #{read}" ==
             "its own error 1, a failed status 1, read by its json 0"
  end

  # === what a call passes ===

  @day ~U[2026-01-02 03:04:05Z]

  defp json_of(value), do: S.jsonify(value, S.jm(["indent", 0]))

  # The body a request goes out with, or its error's code and message.
  defp sent_body(body, point \\ nil) do
    ctx = make_ctx(plain("http://h"))
    if point != nil, do: S.setprop(ctx, "point", H.deep(point))
    headers = S.jm(["content-type", "application/json"])

    S.setprop(ctx, "spec", Spec.new(S.jm([
      "base", "http://h", "path", "a", "method", "POST", "headers", headers, "body", body, "step", "s"
    ])))

    case Utility.make_fetch_def(ctx) do
      {nil, err} -> err.code <> " " <> err.msg
      {fetchdef, nil} -> S.getprop(fetchdef, "body")
    end
  end

  # What a direct call sends, its method, its URL and one header, or its
  # error's code.
  defp asked(args, options \\ []) do
    parent = self()

    fetch = fn url, fetchdef ->
      send(parent, {:asked, {S.getprop(fetchdef, "method"), url, S.getprop(S.getprop(fetchdef, "headers"), "x-a")}})
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> S.jm([]) end]), nil}
    end

    res = ProjectName.direct(plain("http://h", ["system", S.jm(["fetch", fetch])] ++ options), args)
    err = S.getprop(res, "err")

    if err != nil do
      err.code
    else
      assert_received {:asked, sent}
      sent
    end
  end

  test "values: one is read as the one JSON has for it" do
    for {value, want} <- [
          {@day, ~s("2026-01-02T03:04:05Z")},
          {~D[2026-01-02], ~s("2026-01-02")},
          {~N[2026-01-02 03:00:00], ~s("2026-01-02T03:00:00")},
          {~T[03:04:05], ~s("03:04:05")},
          {:open, ~s("open")},
          {URI.parse("http://a/b"), ~s("http://a/b")},
          {Version.parse!("1.2.3"), ~s("1.2.3")},
          {{1, :a}, ~s([1,"a"])},
          {MapSet.new([:x]), ~s(["x"])},
          {1..2, "[1,2]"},
          {[1, [:a, nil]], ~s([1,["a",null]])},
          {["a", "b"], ~s(["a","b"])},
          {[a: 1, b: [c: @day]], ~s({"a":1,"b":{"c":"2026-01-02T03:04:05Z"}})},
          {[a: 1, b: 2, a: 3], ~s({"a":[1,3],"b":2})},
          {%{a: %{"b" => true}}, ~s({"a":{"b":true}})},
          {%{1 => nil}, ~s({"1":null})}
        ] do
      assert {value, json_of(Plain.plain(value))} == {value, want}
      within = Plain.plain(S.jm(["deep", S.jt([value, nil])]))
      assert {value, json_of(within)} == {value, ~s({"deep":[) <> want <> ",null]}"}
    end
  end

  test "values: one that needs no change stays the same node, and bytes and a stream as they are" do
    bytes = <<255, 1>>
    stream = Stream.map([1], & &1)
    given = S.jm(["a", 1, "b", S.jt([S.jm(["c", 2.5])]), "bytes", bytes, "stream", stream, "none", nil])
    assert Plain.plain(given) == given

    changed = Plain.plain(S.jm(["bytes", bytes, "stream", stream, "at", @day]))

    assert {S.getprop(changed, "bytes"), S.getprop(changed, "stream"), S.getprop(changed, "at")} ==
             {bytes, stream, "2026-01-02T03:04:05Z"}
  end

  test "values: an operation reads its match, its data and its control so" do
    ctx =
      Context.new(
        S.jm([
          "opname", "update",
          "reqdata", %{due: @day, tags: MapSet.new([:a])},
          "reqmatch", [id: :e1],
          "ctrl", [throw: false, headers: %{"x-a": 1}]
        ]),
        ProjectName.get_root_ctx(plain("http://h"))
      )

    ctrl = S.getprop(ctx, "ctrl")
    assert json_of(S.getprop(ctx, "reqdata")) == ~s({"due":"2026-01-02T03:04:05Z","tags":["a"]})
    assert json_of(S.getprop(ctx, "reqmatch")) == ~s({"id":"e1"})
    assert {S.getprop(ctrl, "throw_err"), json_of(S.getprop(ctrl, "headers"))} == {false, ~s({"x-a":1})}
  end

  test "values: an entity holds what it is given under text names" do
    ent =
      Enum.find_value(S.keysof(S.getprop(ProjectName.Config.shared_config(), "entity")), fn ename ->
        Omni.entity(plain("http://h"), ename)
      end)

    if ent == nil do
      IO.puts("SKIP an entity's names: this SDK has no entity")
    else
      mod = S.getprop(ent, "_module")
      own = mod.new(S.getprop(ent, "_client"), parent_id: "p1")
      assert json_of(mod.match_get(own)) == ~s({"parent_id":"p1"})
      mod.match_set(own, id: "e1")
      mod.data_set(own, %{name: "one"})
      assert {json_of(mod.match_get(own)), json_of(mod.data_get(own))} == {~s({"id":"e1"}), ~s({"name":"one"})}
      assert json_of(Plain.plain(%{owner: own})) == ~s({"owner":{"name":"one"}})
    end
  end

  test "values: a client takes its options as a map or a keyword list" do
    native = ProjectName.Transfer.plain(Omni.at_path(S.jm(["base", "http://own.test", "auth", Omni.auth_off()])))
    keyed = Enum.map(native, fn {name, value} -> {String.to_atom(name), value} end)

    for options <- [native, keyed], make <- [&ProjectName.new/1, &ProjectName.test(nil, &1)] do
      assert O.option(ProjectName.get_root_ctx(make.(options)), O.entry("base")) == "http://own.test"
    end
  end

  test "values: a body of them is written as JSON, and a text goes as it is" do
    for {body, want} <- [
          {%{at: @day, nums: [1, 0.5]}, ~s({"at":"2026-01-02T03:04:05Z","nums":[1,0.5]})},
          {MapSet.new([5]), "[5]"},
          {5, "5"},
          {false, "false"},
          {"a=1", "a=1"},
          {["a", ["=", ?1]], "a=1"},
          {:a, ~s("a")}
        ] do
      assert {body, sent_body(body)} == {body, want}
    end
  end

  test "values: a body holding one JSON has no form for is refused, and the error names its place" do
    again = S.jm(["n", 1])
    S.setprop(again, "self", again)

    for {body, want} <- [
          {%{items: [%{v: self()}]}, ~s|the value of "items.0.v" has no JSON form (pid)|},
          {%{file: <<255>>}, ~s|the value of "file" has no JSON form (a binary that is not UTF-8 text)|},
          {[f: &is_nil/1], ~s|the value of "f" has no JSON form (function)|},
          {again, ~s|the value of "self" has no JSON form (a circular reference)|},
          {ProjectName.Binary.bytes("hi"), ~s|the value has no JSON form (ProjectName.BinarySource)|}
        ] do
      assert sent_body(body) == "request_body_encode request body: " <> want
    end
  end

  test "values: a long list is read without copying it for each element" do
    for n <- [0, 1, 32, 33, 256, 257, 3000] do
      assert H.elements(S.jt(Enum.to_list(1..n//1))) == Enum.to_list(1..n//1)
    end

    assert H.elements(S.jm(["a", 1])) == [] and H.elements(nil) == []
    assert H.entries(S.jt(["a", nil])) == [{"0", "a"}, {"1", nil}]
    assert H.entries(S.jm(["b", nil, "a", 1])) == [{"a", 1}, {"b", nil}]

    records = S.jt(for i <- 1..20_000, do: S.jm(["id", i]))
    start = System.monotonic_time(:millisecond)
    assert Plain.plain(records) == records
    assert System.monotonic_time(:millisecond) - start < 5000
  end

  # Maps that each hold all of them.
  defp linked do
    all = for _ <- 1..40, do: S.jm([])
    Enum.each(all, &S.setprop(&1, "near", S.jt(all)))
    hd(all)
  end

  test "values: each of many maps that hold each other is read once" do
    want = ~s|request body: the value of "near.0" has no JSON form (a circular reference)|
    start = System.monotonic_time(:millisecond)
    assert sent_body(linked()) == "request_body_encode " <> want

    # The second body of each operation is one that a hook sets.
    set = fn ctx -> S.setprop(S.getprop(ctx, "spec"), "body", linked()) end

    for opname <- ["create", "update", "patch"], hooks <- [[], [request: set]] do
      said =
        try do
          if path_run(path_client(hooks), opname, if(hooks == [], do: linked(), else: S.jm([]))) != nil, do: "sent"
        rescue
          err in ProjectName.Error -> err.code <> " " <> err.msg
        end

      assert said == nil or
               (String.starts_with?(said, "request_body_encode ") and String.contains?(said, want)),
             opname <> ": " <> to_string(said)
    end

    assert System.monotonic_time(:millisecond) - start < 5000
  end

  # Holds a call's URL, its body and two headers, once a hook has set val at a place.
  defp hooked(place, val) do
    parent = self()

    spec = fn ctx ->
      if place in ["reqdata", "reqmatch"], do: S.setprop(ctx, place, val)
      if place == "headers", do: S.setprop(S.getprop(ctx, "ctrl"), place, val)
    end

    request = fn ctx ->
      spec = S.getprop(ctx, "spec")
      if place in ["query", "params"], do: S.setprop(spec, place, val)
      if place == "spec headers", do: S.setprop(spec, "headers", H.deep(val))
      if place == "params", do: S.setprop(spec, "path", S.getprop(spec, "path") <> "/{v}/{w}")
    end

    # Each header as the SDK's own transport writes it.
    asked = fn url, fetchdef ->
      held = for name <- ["v", "w"], do: S.getprop(S.getprop(fetchdef, "headers"), name)
      texts = for val <- held, val != nil, do: Plain.header_text("v", val)
      send(parent, {:asked, Enum.join([url, S.getprop(fetchdef, "body")] ++ texts, " ")})
    end

    path_client(spec: spec, request: request, asked: asked)
  end

  test "values: what a hook sets is read as what a call passes" do
    at = "2026-01-02T03:04:05Z"
    text = "2026-01-02T03%3A04%3A05Z"
    given = %{v: ~U[2026-01-02 03:04:05Z], w: MapSet.new([1, 2])}

    for {place, want} <- [
          {"reqdata", ~s|{"v":"#{at}","w":[1,2]}|},
          {"reqmatch", "?v=#{text}&w=1&w=2"},
          {"query", "?v=#{text}&w=1&w=2"},
          {"params", "/#{text}/1,2"},
          {"headers", " #{at} 1,2"},
          {"spec headers", " #{at} 1,2"}
        ] do
      opname = if place == "reqdata", do: "create", else: "load"

      if path_run(hooked(place, given), opname, S.jm([])) != nil do
        assert_received {:asked, sent}
        assert String.contains?(sent, want), place <> ": " <> sent

        start = System.monotonic_time(:millisecond)
        ctrl = S.jm(["explain", S.jm(["on", true])])

        said =
          try do
            if path_run(hooked(place, %{v: linked(), w: 1}), opname, S.jm([]), ctrl) != nil, do: "sent"
          rescue
            err in ProjectName.Error -> err.msg
          end

        kind = if opname == "load", do: "text", else: "JSON form"
        assert String.contains?(said, ~s|"v.near.0" has no #{kind} (a circular reference)|), place <> ": " <> said
        assert System.monotonic_time(:millisecond) - start < 5000, place
        refute_received {:asked, _}
      end
    end
  end

  test "values: a whole body JSON has no form for is the transport's to send" do
    parent = self()

    fetch = fn _url, fetchdef ->
      send(parent, {:body, S.getprop(fetchdef, "body")})
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> S.jm([]) end]), nil}
    end

    for body <- [make_ref(), {:form, [a: 1]}, fn -> 1 end] do
      assert sent_body(body) == body
      assert "request_body_encode " <> _ = sent_body(self(), %{"body" => %{"kind" => "json"}})

      args = %{path: "a", method: "POST", body: body}
      ProjectName.direct(plain("http://h", ["system", S.jm(["fetch", fetch])]), args)
      assert_received {:body, ^body}
      assert S.getprop(ProjectName.direct(plain("http://127.0.0.1:1"), args), "err").code == "request_body_encode"
    end
  end

  test "values: a direct call takes its arguments in any form that holds names" do
    want =
      asked(S.jm([
        "path", "x/{id}",
        "method", "POST",
        "headers", S.jm(["x-a", "one"]),
        "query", S.jm(["q", S.jt([1, 2])]),
        "params", S.jm(["id", 7])
      ]))

    {method, url, header} = want
    assert {method, header, String.ends_with?(url, "x/7?q=1&q=2")} == {"POST", "one", true}, url

    for {headers, query, params} <- [
          {[{~c"x-a", ~c"one"}], [q: 1, q: 2], [{:id, 7}]},
          {%{"x-a": "one"}, "q=1&q=2", %{id: 7}},
          {[["x-a", :one]], "?q=1&q=2", %{"id" => "7"}}
        ] do
      args = %{path: "x/{id}", method: :post, query: query, params: params}
      assert asked(Map.put(args, :headers, headers)) == want
      assert asked(Map.to_list(Map.put(args, :ctrl, headers: headers))) == want
    end
  end

  test "values: a query given as text follows the one in the path" do
    {_method, url, _header} = asked(path: "x?z=0#end", query: "q=1")
    assert String.ends_with?(url, "?z=0&q=1#end"), url
  end

  test "values: a direct call reads a nil argument as one not given" do
    assert asked(path: nil, method: nil, headers: nil, query: nil, params: nil, body: nil) == asked(%{})
  end

  test "values: a null in a list or a map of the query goes out empty, and a null alone is not sent" do
    {_method, url, _header} = asked(path: "x", query: %{m: %{a: 1, b: nil}, q: ["a", nil, "b"], z: nil})
    assert String.ends_with?(url, "x?a=1&b=&q=a&q=&q=b"), url
  end

  test "values: a list or a map in a path goes out in the simple style, and an empty one fills nothing" do
    for {id, want} <- [
          {["a", "b c"], "a,b%20c"},
          {MapSet.new([1, 2]), "1,2"},
          {[r: 1, g: true, n: nil], "g,true,r,1"},
          {"a,b", "a%2Cb"}
        ] do
      {_method, url, _header} = asked(path: "x/{id}", params: %{id: id})
      assert String.ends_with?(url, "x/" <> want), url
    end

    assert asked(path: "x/{id}", params: %{id: []}) == "url_param_missing"
    assert asked(path: "x/{id}", params: %{id: [".."]}) == "url_param_invalid"
  end

  test "values: a header goes out as text, whatever the call gives" do
    for {value, want} <- [
          {5, "5"},
          {2.5, "2.5"},
          {false, "false"},
          {["a", 1], "a,1"},
          {[a: 1], "a,1"},
          {@day, "2026-01-02T03:04:05Z"},
          {:on, "on"}
        ] do
      {_method, _url, header} = asked(path: "x", headers: %{"x-a" => value})
      assert {value, header} == {value, want}
    end

    ctx = make_ctx(plain("http://h"))
    S.setprop(S.getprop(ctx, "ctrl"), "headers", S.jm(["Cookie", S.jt(["a=1", "b=2"])]))
    S.setprop(ctx, "reqmatch", S.jm(["tags", S.jt(["a", "b"])]))
    arg = %{"name" => "tags", "orig" => "X-Tags", "kind" => "header"}
    S.setprop(ctx, "point", H.deep(%{"args" => %{"header" => [arg]}}))
    headers = Utility.prepare_headers(ctx)
    assert {S.getprop(headers, "Cookie"), S.getprop(headers, "x-tags")} == {"a=1; b=2", "a,b"}
  end

  # A double holds 2**53 and the number after it as one.
  test "values: a number goes out as JavaScript writes it" do
    for {value, want} <- [
          {12_345_678.9, "12345678.9"},
          {0.0005, "0.0005"},
          {0.00005, "0.00005"},
          {0.000001, "0.000001"},
          {0.0000005, "5e-7"},
          {-0.0000000015, "-1.5e-9"},
          {1_767_225_600.123456, "1767225600.123456"},
          {0.1 + 0.2, "0.30000000000000004"},
          {2.0, "2"},
          {-0.0, "0"},
          {1.0e20, "100000000000000000000"},
          {123_456_789_012_345_683_968.0, "123456789012345680000"},
          {1.0e21, "1e+21"},
          {1.5e300, "1.5e+300"},
          {9_007_199_254_740_993, "9007199254740993"},
          {1_000_000_000_000_000_000_000_000_000_000, "1000000000000000000000000000000"}
        ] do
      sent = S.escurl(want)

      {_method, url, header} =
        asked(path: "x/{id}", params: %{id: value}, query: %{q: [value, 1]}, headers: %{"x-a" => value})

      assert {want, header, String.ends_with?(url, "x/#{sent}?q=#{sent}&q=1")} == {want, want, true}, url

      ctx = make_ctx(plain("http://h"))
      S.setprop(ctx, "reqmatch", S.jm(["sid", value]))
      arg = %{"name" => "sid", "orig" => "sid", "kind" => "cookie"}
      S.setprop(ctx, "point", H.deep(%{"args" => %{"cookie" => [arg]}}))
      assert S.getprop(Utility.prepare_headers(ctx), "cookie") == "sid=" <> sent
      assert ProjectName.Binary.item_text(value) == want
    end
  end

  test "values: a number that is a credential is a secret in each of its texts" do
    ctx = S.jm(["cleancfg", Utility.make_clean_config(S.jm(["keys", S.jt(["apikey"])]))])
    Utility.clean_add_sensitive(ctx, S.jm(["apikey", 0.00005]))

    for text <- [to_string(0.00005), S.stringify(0.00005), "0.00005"] do
      assert Utility.clean_impl(ctx, "q=" <> text) == "q=[redacted]"
    end
  end

  test "values: a direct call refuses an argument that holds no names" do
    for given <- [[headers: "X-A: 1"], [query: 5], [params: ["id"]]] do
      assert {given, asked([path: "x"] ++ given)} == {given, "request_args_invalid"}
    end
  end

  test "values: the headers and params options take the same forms" do
    if Enum.all?(["headers", "params"], &(O.entry(&1)["active"] == true)) do
      want = asked([path: "x/{id}"], ["headers", S.jm(["x-a", "one"]), "params", S.jm(["id", 7])])
      {_method, url, header} = want
      assert {header, String.ends_with?(url, "x/7")} == {"one", true}, url

      for {headers, params} <- [{%{"x-a": "one"}, %{id: 7}}, {[{"x-a", "one"}], [{"id", 7}]}] do
        assert asked([path: "x/{id}"], ["headers", headers, "params", params]) == want
      end
    else
      IO.puts("SKIP the forms of an option: this SDK settles one of the two")
    end
  end

  # === a value that has no text, and a list or a map inside another ===

  # An error's code, and its message from the place it names.
  defp refusal(err), do: err.code <> " " <> Regex.replace(~r/\A.*?(?=the value of )/s, err.msg, "")

  defp no_text(at, kind), do: ~s|request_param_encode the value of "#{at}" has no text (#{kind})|

  # What has no text, with where in it that is and what the error calls it.
  defp without_text do
    call = fn -> 1 end
    stream = Stream.map([1], & &1)
    source = ProjectName.Binary.bytes("hi")
    again = S.jm(["n", 1])
    S.setprop(again, "self", again)
    ring = S.jt([1])
    S.setprop(ring, 1, ring)

    [
      {call, "", "function"},
      {self(), "", "pid"},
      {make_ref(), "", "term"},
      {%{a: %{b: <<255>>}}, ".a.b", "a binary that is not UTF-8 text"},
      {stream, "", "Stream"},
      {source, "", "ProjectName.BinarySource"},
      {again, ".self", "a circular reference"},
      {ring, ".1", "a circular reference"},
      {[again], ".0.self", "a circular reference"},
      {[2, call], ".1", "function"},
      {MapSet.new([call]), ".0", "function"},
      {%{a: self()}, ".a", "pid"},
      {%{"a" => [%{b: call}]}, ".a.0.b", "function"},
      {[%{k: source}], ".0.k", "ProjectName.BinarySource"}
    ]
  end

  # The query of a request whose one argument is declared so, or the refusal.
  defp query_of(val, style, explode \\ nil) do
    ctx = make_ctx(plain("http://h"))
    arg = %{"name" => "q", "orig" => "q", "style" => style, "explode" => explode}
    S.setprop(ctx, "point", H.deep(%{"args" => %{"query" => [arg]}}))
    S.setprop(ctx, "spec", spec_of(%{"base" => "http://h", "path" => "a", "query" => %{"q" => val}}))

    case Utility.make_fetch_def(ctx) do
      {nil, err} -> refusal(err)
      {fetchdef, nil} -> S.getprop(fetchdef, "url") |> String.split("?", parts: 2) |> List.last()
    end
  end

  # The cookie header of a call whose one argument is a cookie.
  defp cookies(val) do
    ctx = make_ctx(plain("http://h"))
    S.setprop(ctx, "reqmatch", S.jm(["q", Plain.plain(val)]))
    arg = %{"name" => "q", "orig" => "q", "kind" => "cookie"}
    S.setprop(ctx, "point", H.deep(%{"args" => %{"cookie" => [arg]}}))
    S.getprop(Utility.prepare_headers(ctx), "cookie")
  end

  test "values: a list or a map inside another goes out as its JSON text" do
    held = ~s({"d":"2026-01-02T03:04:05Z","n":null,"t":"a\\"b, c"})

    for {val, items, named} <- [
          {%{a: %{b: 1}}, ["a", ~s({"b":1})], [{"a", ~s({"b":1})}]},
          {[%{a: 1}, 2], [~s({"a":1}), "2"], [{"q", ~s({"a":1})}, {"q", "2"}]},
          {[[1, 2], MapSet.new([3])], ["[1,2]", "[3]"], [{"q", "[1,2]"}, {"q", "[3]"}]},
          {%{a: {1, 2.5}}, ["a", "[1,2.5]"], [{"a", "[1,2.5]"}]},
          {[[], %{}], ["[]", "{}"], [{"q", "[]"}, {"q", "{}"}]},
          {[%{t: "a\"b, c", n: nil, d: @day}], [held], [{"q", held}]}
        ] do
      {_method, url, header} = asked(path: "x/{v}", params: %{v: val}, query: %{q: val}, headers: %{"x-a" => val})
      pairs = for {name, text} <- named, do: name <> "=" <> S.escurl(text)
      sent = "x/" <> Enum.map_join(items, ",", &S.escurl/1) <> "?" <> Enum.join(pairs, "&")
      assert {String.ends_with?(url, sent), header} == {true, Enum.join(items, ",")}, url
      assert cookies(val) == Enum.join(pairs, "; ")
    end
  end

  test "values: a list or a map inside another goes out so under each style of a query" do
    one = S.escurl(~s({"b":1}))
    two = S.escurl("[1,2]")
    names = %{a: %{b: 1}, c: [1, 2]}
    items = [%{b: 1}, [1, 2], 3]

    for {val, style, explode, want} <- [
          {names, nil, nil, "a=#{one}&c=#{two}"},
          {names, "form", false, "q=a,#{one},c,#{two}"},
          {items, "form", false, "q=#{one},#{two},3"},
          {items, "spaceDelimited", false, "q=#{one}%20#{two}%203"},
          {items, "pipeDelimited", false, "q=#{one}%7C#{two}%7C3"},
          {items, "tabDelimited", false, "q=#{one}%09#{two}%093"}
        ] do
      assert {style, query_of(val, style, explode)} == {style, want}
    end
  end

  test "values: under deepObject a list of plain values in a map is its items" do
    for {val, want} <- [
          {[500, 1000], "500,1000"},
          {["Brand", "a, b"], "Brand,a, b"},
          {[1, nil, true], "1,true"},
          {[URI.parse("http://a/b"), @day], "http://a/b,2026-01-02T03:04:05Z"},
          {nil, ""}
        ] do
      assert query_of(%{a: val, z: 1}, "deepObject") == "q%5Ba%5D=" <> S.escurl(want) <> "&q%5Bz%5D=1"
    end

    for none <- [[], [nil]], do: assert(query_of(%{a: none, z: 1}, "deepObject") == "q%5Bz%5D=1")
    assert query_of(%{a: [1, self()]}, "deepObject") == no_text("q.a.1", "pid")
  end

  test "values: a binary that is not UTF-8 goes out as its bytes" do
    given = [path: "x/{v}", params: %{v: <<255>>}, query: %{q: [<<254>>, 1]}, headers: %{"x-a" => [<<255>>, 1]}]
    {_method, url, header} = asked(given)
    assert {String.ends_with?(url, "x/%FF?q=%FE&q=1"), header} == {true, <<255, ",1">>}, url
  end

  test "values: a raw request refuses one without a text" do
    parent = self()

    fetch = fn url, _fetchdef ->
      send(parent, {:asked, url})
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "json", fn -> S.jm([]) end]), nil}
    end

    sdk = plain("http://h", ["system", S.jm(["fetch", fetch])])

    for {val, at, kind} <- without_text(),
        args <- [
          %{path: "x/{v}", params: %{v: val}},
          %{path: "x", query: %{q: 1, v: val}},
          %{path: "x", headers: %{v: val}},
          %{path: "x", ctrl: %{headers: %{v: val}}}
        ] do
      want = no_text("v" <> at, kind)
      res = ProjectName.direct(sdk, args)
      assert {S.getprop(res, "ok"), refusal(S.getprop(res, "err"))} == {false, want}
      assert refusal(assert_raise(ProjectName.Error, fn -> ProjectName.prepare(sdk, args) end)) == want
    end

    refute_received {:asked, _}
  end

  test "values: an operation refuses one without a text, by the name its call gives it" do
    parent = self()
    declared = fn name -> [%{"name" => name, "orig" => "X-" <> name}] end

    args = %{
      "params" => [%{"name" => "id", "orig" => "id", "reqd" => true}],
      "query" => declared.("filter"),
      "header" => declared.("trace"),
      "cookie" => declared.("sid")
    }

    # Runs in the process of the call, which is this one.
    hook = fn ctx ->
      with {place, val} <- Process.get(:placed), do: S.setprop(S.getpath(ctx, "spec." <> place), "v", val)
    end

    asked = fn url, _fetchdef -> send(parent, {:asked, url}) end
    sdk = path_client(parts: ["a", "{id}"], args: args, request: hook, asked: asked)

    for opname <- ["load", "create", "update", "patch", "remove"],
        path_run(sdk, opname, %{"id" => "i1"}) != nil do
      assert_received {:asked, _}

      said = fn arg, ctrl, match ->
        try do
          path_run(sdk, opname, arg, ctrl, match)
          "answered"
        rescue
          err in ProjectName.Error -> refusal(err)
        end
      end

      for {val, at, kind} <- without_text() do
        # A source given as an argument is refused earlier, as one in any field that is not binary.
        for name <- ["id", "filter", "trace", "sid"] do
          got = said.(Map.put(%{"id" => "i1"}, name, val), nil, nil)
          early = kind == "ProjectName.BinarySource" and String.starts_with?(got, "binary_source_refused ")
          assert early or got == no_text(name <> at, kind), opname <> ": " <> got
        end

        assert said.(%{"id" => "i1"}, %{headers: %{"x-a" => val}}, nil) == no_text("x-a" <> at, kind)
        assert said.(%{}, nil, %{"id" => val}) == no_text("id" <> at, kind)

        for place <- ["params", "query", "headers"] do
          Process.put(:placed, {place, val})
          assert {place, said.(%{"id" => "i1"}, nil, nil)} == {place, no_text("v" <> at, kind)}
        end

        Process.delete(:placed)
      end

      refute_received {:asked, _}
    end
  end

  test "values: test mode refuses one without a text too, and retry does not repeat it" do
    parent = self()
    has? = fn name -> S.getpath(ProjectName.Config.shared_config(), "feature." <> name) != nil end

    on =
      S.jm([
        "test", S.jm(["active", true]),
        "cache", S.jm(["active", has?.("cache")]),
        "retry", S.jm(["active", has?.("retry"), "sleep", fn ms -> send(parent, {:slept, ms}) end])
      ])

    sdk = path_client(on: on)

    for opname <- ["load", "remove"] do
      said =
        try do
          if path_run(sdk, opname, %{"q" => self()}) != nil, do: "answered"
        rescue
          err in ProjectName.Error -> refusal(err)
        end

      assert said in [nil, no_text("q", "pid")], opname
    end

    refute_received {:slept, _}
  end

  defp codec?(kind) do
    codec = S.getprop(ProjectName.get_utility(plain("http://h")), "codec")
    is_function(S.getprop(codec, kind), 3)
  end

  # What a form or a multipart body of one field is sent as, or the error's code
  # and message. The definition declares the field named file binary.
  defp form_of(kind, name, val, style \\ nil) do
    ctx = make_ctx(plain("http://h"), "create")
    fields = [%{"name" => name, "binary" => name == "file", "style" => style}]
    S.setprop(ctx, "op", ProjectName.Operation.new(S.jm(["name", "create", "input", "data"])))
    S.setprop(ctx, "point", H.deep(%{"transform" => %{"req" => "`reqdata`"}, "body" => %{"kind" => kind, "fields" => fields}}))
    S.setprop(ctx, "reqdata", Plain.name_map(%{name => val}))
    S.setprop(ctx, "spec", spec_of())
    body = Utility.prepare_body(ctx)
    if is_exception(body), do: body.code <> " " <> body.msg, else: body
  end

  defp no_form(at, kind), do: ~s|request_body_encode request body: the value of "#{at}" has no JSON form (#{kind})|

  test "values: a field of a form is refused where JSON has no form for it" do
    if codec?("form") do
      again = S.jm(["n", 1])
      S.setprop(again, "self", again)

      assert form_of("form", "v", [%{a: %{b: "r"}}, ["a", 2], "b", 5, <<255>>]) ==
               "v=%7B%22a%22%3A%7B%22b%22%3A%22r%22%7D%7D&v=%5B%22a%22%2C2%5D&v=b&v=5&v=%FF"

      for {val, at, kind} <- [
            {self(), "", "pid"},
            {again, ".self", "a circular reference"},
            {[1, make_ref()], ".1", "term"},
            {%{at: [<<255>>]}, ".at.0", "a binary that is not UTF-8 text"},
            {Stream.map([1], & &1), "", "Stream"},
            {fn _, _ -> 1 end, "", "function"}
          ] do
        assert form_of("form", "v", val) == no_form("v" <> at, kind)
      end
    else
      IO.puts("SKIP the fields of a form: this SDK sends none")
    end
  end

  # The text that sends the pairs of a row, as a query, as a form, or as the
  # multipart body that parts them where the sent one does.
  defp pairs_text("multipart", pairs, sent) do
    [edge | _] = String.split(sent, "\r\n", parts: 2)
    edge = String.replace_suffix(edge, "--", "")

    parts =
      for pair <- String.split(pairs, "&", trim: true) do
        [name, text] = String.split(pair, "=", parts: 2)
        edge <> ~s(\r\nContent-Disposition: form-data; name="#{name}"\r\n\r\n) <> text <> "\r\n"
      end

    Enum.join(parts) <> edge <> "--\r\n"
  end

  defp pairs_text(kind, pairs, _sent) do
    text = Regex.replace(~r/[^=&]+/, pairs, fn part -> S.escurl(part) end)
    if kind == "form", do: String.replace(text, "%20", "+"), else: text
  end

  test "values: under deepObject a list or a map goes out in brackets" do
    kinds = Enum.filter(["form", "multipart"], &codec?/1)

    # A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    for {val, sent, asked} <- [
          {"x y", "q=x y", nil},
          {%{"b" => 1, "c d" => "x y"}, "q[b]=1&q[c d]=x y", nil},
          {%{b: %{c: 2, d: %{e: true}}}, "q[b][c]=2&q[b][d][e]=true", nil},
          {["x y", 2, false], "q[]=x y&q[]=2&q[]=false", nil},
          {{1, 2}, "q[]=1&q[]=2", nil},
          {[%{b: "p", c: 2}, [b: "r"]], "q[0][b]=p&q[0][c]=2&q[1][b]=r", nil},
          {[1, %{b: 2}, "c"], "q[0]=1&q[1][b]=2&q[2]=c", nil},
          {[[1, 2], [3]], "q[0][]=1&q[0][]=2&q[1][]=3", nil},
          {%{b: [1, "x y"]}, "q[b][]=1&q[b][]=x y", "q[b]=1,x y"},
          {%{b: %{c: [1, 2]}}, "q[b][c][]=1&q[b][c][]=2", nil},
          {%{b: [%{c: 1, d: [2, 3]}, 4]}, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", nil},
          {%{b: [[1], 2]}, "q[b][0][]=1&q[b][1]=2", nil},
          {[nil, 1], "q[]=1", nil},
          {[nil, %{b: 1, c: nil}], "q[1][b]=1", nil},
          {%{b: nil, c: %{d: nil}, e: [nil]}, "", "q[b]="},
          {%{}, "", nil},
          {[], "", nil},
          {%{b: %{}, c: [], d: [%{}]}, "", nil},
          {%{b: "", c: [""]}, "q[b]=&q[c][]=", "q[b]=&q[c]="},
          {%{b: @day, c: [%{d: 9_007_199_254_740_993}]}, "q[b]=2026-01-02T03:04:05Z&q[c][0][d]=9007199254740993", nil},
          {%{b: URI.parse("r"), c: [%{d: URI.parse("s")}]}, "q[b]=r&q[c][0][d]=s", nil}
        ] do
      query = pairs_text("query", asked || sent, nil)

      for explode <- [nil, false] do
        assert {val, query_of(val, "deepObject", explode)} == {val, if(query == "", do: "http://h/a", else: query)}
      end

      for kind <- kinds do
        said = form_of(kind, "q", val, "deepObject")
        assert {val, said} == {val, pairs_text(kind, sent, said)}
      end
    end

    deep = [%{b: self()}]
    assert query_of(%{a: deep}, "deepObject") == no_text("q.a.0.b", "pid")
    assert query_of(%{a: %{b: <<255>>}}, "deepObject") == "q%5Ba%5D%5Bb%5D=%FF"
    source = ProjectName.Binary.bytes("hi")

    for kind <- kinds do
      assert form_of(kind, "q", deep, "deepObject") == no_form("q.0.b", "pid")
      assert form_of(kind, "file", %{b: source}, "deepObject") == no_form("file.b", "ProjectName.BinarySource")
    end
  end

  test "values: a file of a multipart is taken or refused as a whole body is" do
    if codec?("multipart") do
      stream = Stream.map(["hi"], & &1)

      for {val, want} <- [
            {"hi", ["hi"]},
            {<<255, 1>>, [<<255, 1>>]},
            {ProjectName.Binary.bytes("hi"), ["hi"]},
            {7, ["7"]},
            {2.5, ["2.5"]},
            {true, ["true"]},
            {:open, ["open"]},
            {@day, ["2026-01-02T03:04:05Z"]},
            {%{a: [1]}, [~s({"a":[1]})]},
            {["a", nil, 2], ["a", "2"]}
          ] do
        parts =
          for part <- String.split(form_of("multipart", "file", val), "\r\n--"),
              [_head, held] <- [String.split(part, "\r\n\r\n", parts: 2)],
              do: held

        assert parts == want
      end

      for val <- [stream, ["a", stream], File.stream!("a.txt"), fn _, _ -> 1 end] do
        assert form_of("multipart", "file", val) ==
                 ~s|binary_feature_inactive The multipart field "file" holds a stream, | <>
                   "which needs the binary feature: pass bytes or a source."
      end

      for {val, at, kind} <- [
            {self(), "", "pid"},
            {fn -> 1 end, "", "function"},
            {%File.Stat{}, "", "File.Stat"},
            {["a", make_ref()], ".1", "term"},
            {%{of: stream}, ".of", "Stream"}
          ] do
        assert form_of("multipart", "file", val) == no_form("file" <> at, kind)
      end
    else
      IO.puts("SKIP the files of a multipart: this SDK sends none")
    end
  end
end
