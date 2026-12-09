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
