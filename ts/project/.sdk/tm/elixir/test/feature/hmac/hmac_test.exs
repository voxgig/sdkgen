# The elixir port of tm/ts/test/feature/hmac/Hmac.test.ts.

defmodule ProjectName.HmacTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Feature.Hmac

  # The vendor's published example request, and the same request as a POST.
  @apikey "api_0c169931aa624727a6d7202ab1e9d320"
  @secret "6bf6b48e1794489598bbef89aab69948"
  @nonce "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
  @now 1_664_932_648
  @base "https://api.payconex.net"
  @path "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
  @header "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " <>
            "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " <>
            "timestamp=\"1664932648\", " <>
            "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""
  @posted_body "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
  @posted_header "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " <>
                   "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " <>
                   "timestamp=\"1664932648\", " <>
                   "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

  # The vendor's format as the generator compiles it.
  @vendor_format %{
    "header" => "authorization",
    "value" => ["Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp",
                "\", response=\"", "signature", "\""],
    "sign" => ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""],
    "digest" => "sha256", "decode" => "utf8", "output" => "hex",
    "body" => %{"digest" => "sha256", "output" => "hex"},
    "nonce" => %{"bytes" => 32, "output" => "hex"},
    "time" => "unix", "path" => "path"
  }

  @rfc4231 [
    {"sha256", "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"},
    {"sha512",
     "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" <>
       "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"}
  ]

  # Numbers parse from the config as whichever type the JSON reader picks.
  defp plain(v) do
    cond do
      is_number(v) -> trunc(v)
      S.ismap(v) -> Map.new(S.keysof(v), fn k -> {to_string(k), plain(S.getprop(v, k))} end)
      is_map(v) -> Map.new(v, fn {k, x} -> {to_string(k), plain(x)} end)
      S.islist(v) -> Enum.map(elems(v), &plain/1)
      is_list(v) -> Enum.map(v, &plain/1)
      true -> v
    end
  end

  defp elems(v) do
    if S.islist(v) and S.size(v) > 0, do: Enum.map(0..(S.size(v) - 1), &S.getelem(v, &1)), else: []
  end

  defp scheme do
    S.getprop(ProjectName.Config.shared_config(), "schemes")
    |> elems()
    |> Enum.find(&(S.ismap(&1) and S.getprop(&1, "kind") == "hmac"))
  end

  defp format, do: (scheme() && S.getprop(scheme(), "hmac")) || S.jm([])
  defp signheader, do: S.getprop(format(), "header") || "authorization"
  defp vendor?, do: scheme() != nil and plain(format()) == @vendor_format

  defp hashes? do
    "bodyhash" in (Enum.map(elems(S.getprop(format(), "sign")), &to_string/1) ++
                     Enum.map(elems(S.getprop(format(), "value")), &to_string/1))
  end

  defp has_feature(name), do: S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), name) != nil

  # Decided as this file compiles, so ExUnit can skip and say why.
  @noscheme if(nil == (S.getprop(ProjectName.Config.shared_config(), "schemes") |> then(fn v ->
                 if S.islist(v) and S.size(v) > 0,
                   do: Enum.find(Enum.map(0..(S.size(v) - 1), &S.getelem(v, &1)),
                         &(S.ismap(&1) and S.getprop(&1, "kind") == "hmac"))
               end)),
               do: "this SDK's API declares no hmac scheme")

  defp hex(bytes), do: Base.encode16(bytes, case: :lower)

  defp hmac_on, do: S.jm(["hmac", S.jm(["active", true])])
  defp named(name, kvs \\ []), do: S.jm(["name", name, "active", true] ++ kvs)

  # A client of the hmac scheme, in test mode unless told otherwise, whose
  # transport records what it is sent and answers with the statuses given.
  defp client(over \\ []) do
    statuses = Keyword.get(over, :statuses, [200])
    seam = Keyword.get(over, :seam, ["now", @now, "nonce", @nonce])
    t = :ets.new(:hmac_sent, [:public, :ordered_set])

    fetch = fn url, fetchdef ->
      headers = S.getprop(fetchdef, "headers")
      n = :ets.info(t, :size) + 1

      hs =
        if S.ismap(headers),
          do: Map.new(S.keysof(headers), fn k -> {to_string(k), S.getprop(headers, k)} end),
          else: %{}

      :ets.insert(t, {n, %{url: url, method: to_string(S.getprop(fetchdef, "method")), headers: hs,
                           body: S.getprop(fetchdef, "body")}})
      status = Enum.at(statuses, min(n, length(statuses)) - 1)

      {S.jm([
         "status", status,
         "statusText", if(status < 400, do: "OK", else: "ERR"),
         "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> S.jm(["id", "i1"]) end
       ]), nil}
    end

    sdk =
      ProjectName.new(
        S.jm([
          "test", S.jm(["active", Keyword.get(over, :test, true)]),
          "apikey", Keyword.get(over, :apikey, @apikey),
          "secret", Keyword.get(over, :secret, @secret),
          "base", @base, "prefix", "", "suffix", "",
          "auth", S.jm(["scheme", scheme() && S.getprop(scheme(), "name")]),
          "system", S.jm(["fetch", fetch] ++ seam),
          "feature", Keyword.get(over, :feature, hmac_on())
        ])
      )

    {sdk, fn -> :ets.tab2list(t) |> Enum.map(&elem(&1, 1)) end}
  end

  defp hmac_of(sdk), do: Enum.find(S.getprop(sdk, "features"), &(S.getprop(&1, "name") == "hmac"))
  defp counts(sdk), do: {S.getprop(hmac_of(sdk), "signed"), S.getprop(hmac_of(sdk), "refused")}

  defp direct(sdk, method, body \\ nil) do
    args = S.jm(["method", method, "path", @path])
    if body != nil, do: S.setprop(args, "body", body)
    ProjectName.direct(sdk, args)
  end

  defp sig(req), do: Map.get(req.headers, signheader())

  # What :crypto signs for a request the transport received, in the vendor's format.
  defp verify(req) do
    [_, nonce, timestamp, response] =
      Regex.run(~r/nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/, req.headers["authorization"])

    body = if is_binary(req.body), do: req.body, else: ""
    signed = "#{req.method} #{URI.parse(req.url).path}\n#{nonce}\n#{timestamp}\n\n#{hex(:crypto.hash(:sha256, body))}"
    assert hex(:crypto.mac(:hmac, :sha256, @secret, signed)) == response
    nonce
  end

  # Every entity accessor on the client, with the module its operations live
  # in, by the entity names the generated config declares. The main module's
  # other one-argument functions are not accessors: `new/1` handed the client
  # as its options builds without end.
  defp accessors(sdk) do
    ents = S.getprop(ProjectName.Config.shared_config(), "entity")
    names = if S.ismap(ents), do: Enum.sort(S.keysof(ents)), else: []
    Code.ensure_loaded(ProjectName)

    Enum.flat_map(names, fn name ->
      fun = String.to_atom(to_string(name))
      ent = if function_exported?(ProjectName, fun, 2), do: apply(ProjectName, fun, [sdk, nil]), else: nil
      if S.ismap(ent) and is_atom(S.getprop(ent, "_module")), do: [{fun, ent}], else: []
    end)
  end

  defp call(sdk, {fun, op, match}) do
    ent = apply(ProjectName, fun, [sdk])
    apply(S.getprop(ent, "_module"), String.to_atom(op), [ent, S.jm(Enum.flat_map(match, fn {k, v} -> [k, v] end)), S.jm([])])
  end

  # The first operation, of those named, that completes against a plain 200:
  # with no arguments, else with every path parameter its points declare.
  defp usable_op(only \\ nil) do
    {probe, _} = client(feature: S.jm([]))
    entities = S.getprop(ProjectName.Config.shared_config(), "entity")

    Enum.find_value(accessors(probe), fn {fun, ent} ->
      opdefs = S.getprop(S.getprop(entities, S.getprop(ent, "_name")), "op")
      ops = if S.ismap(opdefs), do: Enum.sort(S.keysof(opdefs)), else: []

      Enum.find_value(Enum.filter(ops, &(only == nil or &1 in only)), fn op ->
        params =
          for point <- elems(S.getprop(S.getprop(opdefs, op), "points")),
              p <- elems(S.getpath(point, "args.params")),
              is_binary(S.getprop(p, "name")),
              do: S.getprop(p, "name")

        Enum.find_value([%{}, Map.new(params, &{&1, "p1"})], fn match ->
          target = {fun, op, match}

          try do
            {sdk, _} = client(feature: S.jm([]))
            call(sdk, target)
            target
          rescue
            _ -> nil
          catch
            _, _ -> nil
          end
        end)
      end)
    end)
  end

  describe "hmac" do
    @describetag skip: @noscheme || false

    test "a GET is signed as the vendor example is" do
      if vendor?() do
        {sdk, sent} = client()
        assert S.getprop(direct(sdk, "GET"), "ok") == true
        assert hd(sent.()).headers["authorization"] == @header
        assert counts(sdk) == {1, 0}
      else
        IO.puts("SKIP hmac: this SDK's hmac scheme does not sign as the vendor example does")
      end
    end

    test "a POST hashes its body exactly as sent" do
      if vendor?() do
        {sdk, sent} = client()
        assert S.getprop(direct(sdk, "POST", @posted_body), "ok") == true
        assert hd(sent.()).body == @posted_body
        assert hd(sent.()).headers["authorization"] == @posted_header
      else
        IO.puts("SKIP hmac: this SDK's hmac scheme does not sign as the vendor example does")
      end
    end

    test "a retry is signed afresh, wherever hmac is activated" do
      if has_feature("retry") do
        retry = named("retry", ["minDelay", 1, "jitter", false])
        hmac = named("hmac")

        for feature <- [S.jt([hmac, retry]), S.jt([retry, hmac])] do
          {sdk, sent} = client(feature: feature, statuses: [503, 200], seam: ["now", @now])
          assert S.getprop(direct(sdk, "GET"), "ok") == true
          [a, b] = sent.()
          assert sig(a) != sig(b)
          if vendor?(), do: assert(verify(a) != verify(b))
          assert counts(sdk) == {2, 0}
        end
      else
        IO.puts("SKIP hmac: this SDK was generated without the retry feature")
      end
    end

    test "a retried write keeps its idempotency key and is signed afresh" do
      write = if has_feature("retry") and has_feature("idempotency"), do: usable_op(["create", "update", "remove"])

      if write != nil do
        {sdk, sent} =
          client(statuses: [503, 200], seam: ["now", @now],
            feature: S.jt([named("idempotency"), named("retry", ["minDelay", 1, "jitter", false]), named("hmac")]))

        call(sdk, write)
        [a, b] = sent.()
        assert is_binary(a.headers["Idempotency-Key"]) and a.headers["Idempotency-Key"] == b.headers["Idempotency-Key"]
        assert sig(a) != sig(b)
      else
        IO.puts("SKIP hmac: no retried write: a feature or a write that completes against a plain 200 is absent")
      end
    end

    test "a response served from the cache is never signed" do
      if has_feature("cache") do
        {sdk, sent} = client(feature: S.jt([named("cache", ["ttl", 10000]), named("hmac")]))
        direct(sdk, "GET")
        direct(sdk, "GET")
        assert length(sent.()) == 1
        assert counts(sdk) == {1, 0}
      else
        IO.puts("SKIP hmac: this SDK was generated without the cache feature")
      end
    end

    test "a stream body is refused, naming it, before it is sent" do
      if hashes?() do
        {sdk, sent} = client()
        res = direct(sdk, "POST", Stream.map([<<1, 2, 3>>], & &1))
        assert S.getprop(res, "ok") != true
        err = S.getprop(res, "err")
        assert err.code == "hmac_body"
        assert String.contains?(Exception.message(err), "a stream body")
        assert sent.() == []
        assert counts(sdk) == {0, 1}
      else
        IO.puts("SKIP hmac: this SDK's hmac scheme does not hash the body")
      end
    end

    test "the time and nonce options are read in test mode only" do
      {a, asent} = client()
      {b, bsent} = client()
      direct(a, "GET")
      direct(b, "GET")
      assert sig(hd(asent.())) == sig(hd(bsent.()))

      {live, lsent} = client(test: false)
      direct(live, "GET")
      assert sig(hd(asent.())) != sig(hd(lsent.()))
      refute String.contains?(sig(hd(lsent.())), @nonce)
    end

    test "a test client without its credentials is sent unsigned" do
      {sdk, sent} = client(apikey: "", secret: "")
      assert S.getprop(direct(sdk, "GET"), "ok") == true
      assert sig(hd(sent.())) == nil
      assert counts(sdk) == {0, 0}
    end

    test "a live client of the scheme without the feature is refused" do
      err = assert_raise ProjectName.Error, fn -> client(test: false, feature: S.jm([])) end
      assert Regex.match?(~r/hmac_inactive|signs every request/, "#{err.code} #{Exception.message(err)}")
    end

    test "neither a credential nor a signature reaches a diagnostic" do
      canary = ["CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4"]
      forms = Enum.flat_map(canary, fn v -> [v, Base.encode64(v), URI.encode_www_form(v)] end)
      records = :ets.new(:hmac_records, [:public, :duplicate_bag])
      sink = fn rec -> :ets.insert(records, {:rec, rec}) end
      feature = hmac_on()

      on = fn name, kvs ->
        if has_feature(name), do: S.setprop(feature, name, S.jm(["active", true] ++ kvs))
      end

      on.("log", ["logger", sink])
      on.("debug", ["trace", true, "onEntry", sink])
      on.("audit", ["sink", sink])
      on.("telemetry", ["exporter", sink])

      # Each call is answered once with success and once with a failure.
      op = usable_op()
      {sdk, sent} = client(apikey: Enum.at(canary, 0), secret: Enum.at(canary, 1), feature: feature,
                           statuses: [200, 401, 200, 401])

      results =
        for target <- if(op, do: [op, op], else: []) do
          try do
            call(sdk, target)
          rescue
            e -> e
          end
        end

      results =
        results ++
          Enum.flat_map([nil, @posted_body], fn body ->
            res = direct(sdk, if(body, do: "POST", else: "GET"), body)
            [res, S.getprop(res, "err")]
          end)

      assert sent.() != [] and Enum.all?(sent.(), &is_binary(sig(&1)))
      recs = Enum.map(:ets.lookup(records, :rec), &elem(&1, 1))
      if op != nil and S.size(feature) > 1, do: assert(recs != [])

      swept = Enum.map_join(recs ++ results, "\n", &text/1)

      for value <- forms ++ Enum.map(sent.(), &sig/1) do
        refute String.contains?(swept, value), "emitted: " <> value
      end
    end
  end

  # The context an error carries stays out of every serialiser, and an entity
  # reaches its client, so neither is read here.
  defp text(v) do
    cond do
      is_exception(v) ->
        Exception.message(v) <> " " <> text(Map.get(v, :result)) <> " " <> text(Map.get(v, :spec))

      S.ismap(v) and S.getprop(v, "_module") != nil ->
        json(ProjectName.EntityBase.data_get(v))

      S.ismap(v) ->
        Enum.map_join(S.keysof(v), " ", fn k -> "#{k} " <> text(S.getprop(v, k)) end)

      is_map(v) and not is_struct(v) ->
        Enum.map_join(v, " ", fn {k, x} -> "#{inspect(k)} " <> text(x) end)

      is_list(v) ->
        Enum.map_join(v, " ", &text/1)

      is_binary(v) ->
        v

      true ->
        json(v)
    end
  end

  defp json(v) do
    S.jsonify(v)
  rescue
    _ -> inspect(v)
  end

  test "the signing primitive meets RFC 4231 test case 2" do
    for {digest, expected} <- @rfc4231 do
      assert hex(Hmac.hmac(digest, "Jefe", "what do ya want for nothing?")) == expected
    end
  end
end
