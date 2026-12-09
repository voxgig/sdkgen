# ProjectName SDK construction test
#
# A client built with no credential, outside test mode, as this SDK's config
# describes it: created, with its one request carrying none, unless the
# project requires the credential, when construction is refused.

defmodule ProjectName.ConstructionTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  # A base of its own, so the client takes the first scheme, not a server's.
  @keyless_base "https://keyless.example.test"

  test "keyless" do
    config = ProjectName.Config.shared_config()
    options = map_or(S.getprop(config, "options"), S.jm([]))
    schemes = S.getprop(config, "schemes")

    scheme =
      if S.islist(schemes) and S.size(schemes) > 0,
        do: map_or(S.getelem(schemes, 0), S.jm([])),
        else: S.jm([])

    credential = listed(S.getprop(scheme, "credential")) || listed(S.getprop(config, "credential")) || []
    auth = map_or(S.getprop(scheme, "auth"), map_or(S.getprop(options, "auth"), S.jm([])))
    configured =
      Enum.any?(["apikey", "secret"], fn name ->
        value = S.getprop(options, name)
        is_binary(value) and value != ""
      end)

    cond do
      "hmac" == S.getprop(scheme, "kind") ->
        IO.puts("keyless: skipped, the first scheme signs, which the hmac feature does")

      configured ->
        IO.puts("keyless: skipped, this SDK's config sets a credential")

      [] != credential ->
        refused(credential)

      true ->
        sends(auth)
    end
  end

  # The keyless client's request answered 401, through the steps an operation
  # takes from its point to its response: the error names the options the
  # scheme takes that the client has not set, and only those. With auth
  # switched off it says that, and with a credential it reads as it always has.
  test "keyless 401" do
    config = ProjectName.Config.shared_config()
    options = map_or(S.getprop(config, "options"), S.jm([]))
    schemes = S.getprop(config, "schemes")

    scheme =
      if S.islist(schemes) and S.size(schemes) > 0,
        do: map_or(S.getelem(schemes, 0), S.jm([])),
        else: S.jm([])

    credential = listed(S.getprop(scheme, "credential")) || listed(S.getprop(config, "credential")) || []
    needs = listed(S.getprop(scheme, "needs")) || listed(S.getprop(config, "needs")) || []
    configured =
      Enum.any?(["apikey", "secret"], fn name ->
        value = S.getprop(options, name)
        is_binary(value) and value != ""
      end)

    # What the transport was given last, by lower-cased name.
    {:ok, given} = Agent.start_link(fn -> %{} end)

    fetcher = fn _ctx, _url, fetchdef ->
      headers = S.getprop(fetchdef, "headers")

      Agent.update(given, fn _ ->
        if S.ismap(headers),
          do: Map.new(S.keysof(headers), &{String.downcase(&1), S.getprop(headers, &1)}),
          else: %{}
      end)

      {S.jm(["status", 401, "statusText", "Unauthorized",
             "headers", S.jm(["content-type", "application/json"]), "body", "{}",
             "json", fn -> S.jm([]) end]), nil}
    end

    point =
      S.jm(["parts", S.jt([]), "args", S.jm(["params", S.jt([])]), "params", S.jt([]),
            "alias", S.jm([]), "transform", S.jm([])])

    answer = fn extra ->
      client = ProjectName.new(S.jm(["base", @keyless_base, "utility", S.jm(["fetcher", fetcher])] ++ extra))
      utility = ProjectName.get_utility(client)
      ctx = S.getprop(utility, "make_context").(S.jm(["opname", "list", "point", point]), ProjectName.get_root_ctx(client))

      for step <- ["make_spec", "make_request", "make_response"] do
        {_, err} = S.getprop(utility, step).(ctx)
        if err != nil, do: raise(err)
      end

      result = S.getprop(ctx, "result")
      err = S.getprop(result, "err")
      assert "request_status" == if(is_struct(err, ProjectName.Error), do: err.code), inspect(err)
      assert 401 == S.getprop(result, "status")
      err.msg
    end

    bare = "request: 401: Unauthorized"
    named = Enum.join(needs, " and ")

    unset = fn names ->
      ": the " <> Enum.join(names, " and ") <>
        if(length(names) > 1, do: " options are", else: " option is") <> " not set"
    end

    cond do
      "hmac" == S.getprop(scheme, "kind") ->
        IO.puts("keyless: skipped, the first scheme signs, which the hmac feature does")

      configured ->
        IO.puts("keyless: skipped, this SDK's config sets a credential")

      true ->
        if [] == credential do
          assert answer.([]) == if([] == needs, do: bare, else: bare <> unset.(needs))

          IO.puts("keyless: 401 names " <> if([] == needs, do: "no option", else: named))

          if length(needs) > 1 do
            others = tl(needs)
            assert bare <> unset.([hd(needs)]) == answer.(Enum.flat_map(others, &[&1, "k1"]))
            IO.puts("keyless: 401 with " <> Enum.join(others, " and ") <> " set names " <> hd(needs))
          end
        end

        if [] != needs do
          assert bare <> ": auth is switched off for this client" == answer.(["auth", nil])
          IO.puts("keyless: 401 with auth off says so")
        end

        keyed = answer.(Enum.flat_map(if([] == needs, do: ["apikey"], else: needs), &[&1, "k1"]))
        assert bare == keyed
        IO.puts("keyless: 401 with a credential reads " <> keyed)

        # The caller's own header under the scheme's name, its first letter upper
        # case: where it went out, the refusal names no option.
        auth = map_or(S.getprop(scheme, "auth"), map_or(S.getprop(options, "auth"), S.jm([])))
        # The config omits the name where it is the default.
        lower =
          cond do
            is_binary(S.getprop(auth, "name")) -> String.downcase(S.getprop(auth, "name"))
            [] != needs -> "authorization"
            true -> ""
          end
        where = S.getprop(auth, "in")
        where = if is_binary(where) and where != "", do: where, else: "header"

        cond do
          [] != credential ->
            nil

          "header" != where or "" == lower ->
            IO.puts("keyless: 401 with the caller's own header: none, the scheme places no header")

          true ->
            {first, rest} = String.split_at(lower, 1)
            own = String.upcase(first) <> rest

            tally =
              Enum.reduce([[], ["auth", nil]], %{sent: 0, read: 0, removed: 0}, fn off, tally ->
                said = answer.(["headers", S.jm([own, "OWN01"])] ++ off)

                if "OWN01" == Agent.get(given, &Map.get(&1, lower)) do
                  assert bare == said, own <> " went out, yet the refusal reads: " <> said
                  %{tally | sent: tally.sent + 1, read: tally.read + 1}
                else
                  assert [] == needs or String.starts_with?(said, bare <> ": "), said
                  %{tally | removed: tally.removed + 1}
                end
              end)

            IO.puts("keyless: 401 with the caller's own header: sent #{tally.sent}, bare #{tally.read}" <>
                      if(tally.removed > 0, do: ", removed #{tally.removed}", else: ""))
        end
    end
  end

  defp refused(credential) do
    {:ok, sent} = Agent.start_link(fn -> [] end)
    err = assert_raise ProjectName.Error, fn -> ProjectName.new(keyless_opts(sent)) end
    assert "auth_required" == err.code, err.msg

    for name <- credential ++ ["%{\"auth\" => nil}"] do
      assert String.contains?(err.msg, name), err.msg
    end

    assert [] == Agent.get(sent, & &1), "a refused client sent a request"
    IO.puts("keyless: refused without " <> Enum.join(credential, ", "))
  end

  defp sends(auth) do
    {:ok, sent} = Agent.start_link(fn -> [] end)
    client = ProjectName.new(keyless_opts(sent))
    res = ProjectName.direct(client, S.jm(["path", "/keyless", "method", "GET"]))
    assert true == S.getprop(res, "ok"), "the request failed: " <> inspect(S.getprop(res, "err"))

    requests = Agent.get(sent, & &1)
    assert 1 == length(requests), "one request"
    [req] = requests

    seen = inspect(req)
    name = if is_binary(S.getprop(auth, "name")), do: S.getprop(auth, "name"), else: ""
    where = S.getprop(auth, "in")
    where = if is_binary(where) and where != "", do: where, else: "header"
    named = if "header" == where and name != "", do: [String.downcase(name)], else: []

    for header <- ["authorization", "cookie"] ++ named do
      refute Map.has_key?(req.headers, header), header <> " was sent: " <> seen
    end

    refute Enum.any?(Map.values(req.headers), &Regex.match?(~r/^(basic|bearer)\b/i, &1)),
           "a credential header was sent: " <> seen

    if "query" == where and name != "" do
      names = (URI.parse(req.url).query || "") |> URI.query_decoder() |> Enum.map(&elem(&1, 0))
      refute name in names, "the credential parameter was sent: " <> seen
    end

    IO.puts("keyless: sent 1 request, no credential")
  end

  defp keyless_opts(sent) do
    fetcher = fn _ctx, url, fetchdef ->
      given = S.getprop(fetchdef, "headers")

      headers =
        if S.ismap(given) do
          Map.new(S.keysof(given), fn key ->
            value = S.getprop(given, key)
            {String.downcase(key), if(is_binary(value), do: value, else: S.stringify(value))}
          end)
        else
          %{}
        end

      Agent.update(sent, &(&1 ++ [%{url: to_string(url), headers: headers}]))

      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "body", "{}",
             "json", fn -> S.jm([]) end]), nil}
    end

    S.jm(["base", @keyless_base, "utility", S.jm(["fetcher", fetcher])])
  end

  defp map_or(value, alt), do: if(S.ismap(value), do: value, else: alt)

  defp listed(value) do
    if S.islist(value),
      do: Enum.map(S.keysof(value), &S.getelem(value, String.to_integer(&1))),
      else: nil
  end
end
