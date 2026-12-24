# ProjectName SDK construction test
#
# A client built with no credential, outside test mode, as this SDK's config
# describes it: created, with its one request carrying none, unless the
# project requires the credential, when construction is refused.

defmodule ProjectName.ConstructionTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Omni
  alias ProjectName.Option, as: O

  # A base of its own, so the client takes the first scheme, not a server's.
  @keyless_base "https://keyless.example.test"

  test "keyless" do
    config = ProjectName.Config.shared_config()
    options = Omni.at_home(map_or(S.getprop(config, "options"), S.jm([])))
    schemes = S.getprop(config, "schemes")

    scheme =
      if S.islist(schemes) and S.size(schemes) > 0,
        do: map_or(S.getelem(schemes, 0), S.jm([])),
        else: S.jm([])

    credential = listed(S.getprop(scheme, "credential")) || listed(S.getprop(config, "credential")) || []
    auth = map_or(S.getprop(scheme, "auth"), map_or(S.getprop(options, "auth"), S.jm([])))
    configured = Omni.credentialed?(options)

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
    options = Omni.at_home(map_or(S.getprop(config, "options"), S.jm([])))
    schemes = S.getprop(config, "schemes")

    scheme =
      if S.islist(schemes) and S.size(schemes) > 0,
        do: map_or(S.getelem(schemes, 0), S.jm([])),
        else: S.jm([])

    credential = listed(S.getprop(scheme, "credential")) || listed(S.getprop(config, "credential")) || []
    needs = listed(S.getprop(scheme, "needs")) || listed(S.getprop(config, "needs")) || []
    configured = Omni.credentialed?(options)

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
      client = ProjectName.new(Omni.at_path(S.jm(["base", @keyless_base, "utility", S.jm(["fetcher", fetcher])] ++ extra)))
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
            assert bare <> unset.([hd(needs)]) == answer.(Enum.flat_map(others, &[Omni.home_of(&1), "k1"]))
            IO.puts("keyless: 401 with " <> Enum.join(others, " and ") <> " set names " <> hd(needs))
          end
        end

        if [] != needs do
          assert bare <> ": auth is switched off for this client" == answer.(["auth", Omni.auth_off()])
          IO.puts("keyless: 401 with auth off says so")
        end

        keyed =
          answer.(
            if [] != needs,
              do: Enum.flat_map(needs, &[Omni.home_of(&1), "k1"]),
              else: Enum.flat_map(List.wrap(O.slot_id(scheme)), &[Omni.id_home(&1), "k1"])
          )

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
              Enum.reduce([[], ["auth", Omni.auth_off()]], %{sent: 0, read: 0, removed: 0}, fn off, tally ->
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

  # The client reads its options once, from a map of its own that options/1
  # copies, and holds no options key beside it. Its maps are mutable nodes, so
  # each write below has an elixir form: a header added inside the headers of
  # the copy options/1 hands out and of the root context's, a replaced base,
  # and a new map assigned to the root context's options. None changes a request.
  test "a write into the options changes no request" do
    {:ok, sent} = Agent.start_link(fn -> [] end)

    fetcher = fn _ctx, url, fetchdef ->
      given = S.getprop(fetchdef, "headers")

      probes =
        if S.ismap(given),
          do: given |> S.keysof() |> Enum.map(&String.downcase/1) |> Enum.filter(&String.starts_with?(&1, "x-probe-")),
          else: []

      Agent.update(sent, &(&1 ++ [{URI.parse(to_string(url)).host, Enum.sort(probes)}]))

      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "body", "{}",
             "json", fn -> S.jm([]) end]), nil}
    end

    client =
      ProjectName.new(
        Omni.at_path(
          S.jm(["base", @keyless_base, "auth", Omni.auth_off(), "headers", S.jm(["x-probe-a", "1"]),
                "utility", S.jm(["fetcher", fetcher])])
        )
      )

    assert nil == S.getprop(client, "options")
    root = ProjectName.get_root_ctx(client)

    call = fn ->
      res = ProjectName.direct(client, S.jm(["path", "/probe", "method", "GET"]))
      assert true == S.getprop(res, "ok"), inspect(S.getprop(res, "err"))
    end

    call.()
    S.setprop(S.getpath(ProjectName.options(client), Omni.path_of("headers")), "x-probe-b", "2")
    call.()
    S.setprop(S.getpath(S.getprop(root, "options"), Omni.path_of("headers")), "x-probe-c", "3")
    call.()
    S.setpath(S.getprop(root, "options"), Omni.path_of("base"), "https://elsewhere.example.test")
    call.()

    S.setprop(root, "options",
      Omni.at_path(S.jm(["base", "https://other.example.test", "headers", S.jm(["x-probe-d", "4"])])))

    call.()

    assert List.duplicate({URI.parse(@keyless_base).host, ["x-probe-a"]}, 5) == Agent.get(sent, & &1)
    held = S.getpath(ProjectName.options(client), Omni.path_of("headers"))
    assert ["x-probe-a"] == Enum.filter(S.keysof(held), &String.starts_with?(&1, "x-probe-"))
  end

  # An option the spec refuses is the SDK's own error, with struct's words.
  test "an invalid option is refused as options_invalid" do
    err =
      assert_raise ProjectName.Error, fn ->
        ProjectName.new(Omni.at_path(S.jm(["auth", Omni.auth_off(), "headers", "none"])))
      end

    assert "options_invalid" == err.code
    says = "Expected field " <> Omni.path_of("headers") <> " to be map, but found string"
    assert String.starts_with?(Exception.message(err), says), Exception.message(err)
  end

  # A call's own headers replace the client's of the same name in any case,
  # nil removes one, and neither outlives the call. A value under a
  # sensitive name is masked from then on.
  test "a call's headers apply to that call alone" do
    {:ok, sent} = Agent.start_link(fn -> [] end)

    fetcher = fn _ctx, _url, fetchdef ->
      given = S.getprop(fetchdef, "headers")

      probes =
        if S.ismap(given),
          do: for(k <- S.keysof(given), String.starts_with?(String.downcase(k), "x-probe-"),
                  into: %{}, do: {String.downcase(k), S.getprop(given, k)}),
          else: %{}

      Agent.update(sent, &(&1 ++ [probes]))

      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "body", "{}",
             "json", fn -> S.jm([]) end]), nil}
    end

    client =
      ProjectName.new(
        Omni.at_path(
          S.jm(["base", @keyless_base, "auth", Omni.auth_off(),
                "headers", S.jm(["x-probe-a", "1", "x-probe-b", "1"]),
                "utility", S.jm(["fetcher", fetcher])])
        )
      )

    call = fn ctrl ->
      res = ProjectName.direct(client, S.jm(["path", "/probe", "method", "GET", "ctrl", ctrl]))
      assert true == S.getprop(res, "ok"), inspect(S.getprop(res, "err"))
    end

    call.(S.jm(["headers", S.jm(["X-Probe-A", nil, "X-PROBE-B", "2", "x-probe-token", "CALLTOKEN01"])]))
    call.(S.jm([]))

    assert [%{"x-probe-b" => "2", "x-probe-token" => "CALLTOKEN01"}, %{"x-probe-a" => "1", "x-probe-b" => "1"}] ==
             Agent.get(sent, & &1)

    refute String.contains?(ProjectName.Utility.clean(ProjectName.get_root_ctx(client), "CALLTOKEN01"), "CALLTOKEN01")
  end

  # Each option the model moved, retired, finds unused or requires: set where it
  # was, set at all, or left unset, construction is refused, naming where it is
  # set now or why it is not used.
  test "an option where it was is refused" do
    off = fn -> Omni.at_path(S.jm(["auth", Omni.auth_off()])) end
    moves = for entry <- O.entries(), entry["active"] == true, at <- entry["was"] || [], do: at

    {moved, retired} =
      Enum.reduce(O.entries(), {0, 0}, fn entry, {moved, retired} ->
        moved =
          Enum.reduce(if(entry["active"] == true, do: entry["was"] || [], else: []), moved, fn was, moved ->
            given = off.()
            S.setpath(given, was, "x")
            err = refusal(given) || flunk("the #{was} option was taken where it was")
            assert "option_moved" == err.code, err.msg
            # The deepest path set is named: this one, not a moved map above it.
            at = Enum.find(moves, &String.contains?(err.msg, "the #{&1} option has moved: set "))
            assert was == at, err.msg
            moved + 1
          end)

        case entry["retired"] do
          nil ->
            {moved, retired}

          reason ->
            given = off.()
            S.setpath(given, entry["path"], "x")
            refused_with(given, "option_retired", "the #{entry["path"]} option is retired: #{reason}")
            {moved, retired + 1}
        end
      end)

    unused = for {at, "option_unused", said} <- refused_keys(), do: {at, said}

    for {at, said} <- unused do
      given = off.()
      S.setpath(given, at, "x")
      refused_with(given, "option_unused", said)
    end

    required = Enum.filter(O.entries(), &(&1["required"] == true))

    case required do
      [first | _] -> refused_with(off.(), "option_required", "the #{first["path"]} option is required")
      [] -> nil
    end

    IO.puts("options: refused #{moved} moved, #{retired} retired, #{length(unused)} unused, #{length(required)} required")
    assert moved > 0 and retired > 0
  end

  # Of several keys a caller may not set, construction names the deepest, and
  # of keys as deep, the first in slot order.
  test "of several refused keys the deepest is named" do
    keys = refused_keys()

    depth = &length(String.split(&1, "."))

    # The deeper key is set, and the shallower beside it unless the deeper
    # sits beneath it.
    set_together = fn {shallow, _, _}, {deep, code, said} ->
      given = Omni.at_path(S.jm(["auth", Omni.auth_off()]))
      S.setpath(given, deep, "x")
      unless String.starts_with?(deep, shallow <> "."), do: S.setpath(given, shallow, "x")
      refused_with(given, code, said)
    end

    indexed = Enum.with_index(keys)

    pairs =
      for {{first, _, _} = one, i} <- indexed, {{later, _, _} = other, j} <- indexed, j > i, first != later,
          do: {one, other, depth.(first), depth.(later)}

    deeper = Enum.find(pairs, fn {_, _, d, dl} -> d < dl end)
    level = Enum.find(pairs, fn {_, _, d, dl} -> d == dl end)
    if deeper, do: set_together.(elem(deeper, 0), elem(deeper, 1))
    if level, do: set_together.(elem(level, 1), elem(level, 0))

    IO.puts(
      "options: of keys set together, refused the deeper of #{if deeper, do: 1, else: 0} pair(s) " <>
        "and the first of #{if level, do: 1, else: 0} as deep"
    )
  end

  # Each option passed in its earlier form is refused before validation, with
  # the code and the words its table entry carries: the first entry, in slot
  # order, whose earlier form the value is.
  test "an option in its earlier form is refused" do
    entries = O.entries()

    refused =
      Enum.count(entries, fn entry ->
        case entry["earlier"] do
          %{"at" => at, "from" => from} ->
            given =
              if at == Omni.path_of("auth"),
                do: Omni.at_path(S.jm([])),
                else: Omni.at_path(S.jm(["auth", Omni.auth_off()]))

            S.setpath(given, at, former_value(entry, from))

            first =
              Enum.find_value(entries, entry["earlier"], fn other ->
                earlier = other["earlier"]
                if is_map(earlier) and earlier["at"] == at and earlier["from"] == from, do: earlier
              end)

            refused_with(given, first["code"], "the #{first["at"]} option #{first["text"]}")
            true

          _ ->
            false
        end
      end)

    IO.puts("options: refused #{refused} earlier form(s)")
    # The base model's lists and integers each had an earlier form.
    assert refused > 0
  end

  # The server_var_required refusal is cleaned: a credential the base URL
  # carries is masked.
  test "a server variable refusal masks a credential the base URL carries" do
    canary = "zzsecret-q7w8e9"

    given =
      Omni.at_path(
        S.jm([
          "base", "https://user:#{canary}@api.example.test/bot{zzvar}",
          "clean", S.jm(["values", S.jt([canary])])
        ])
      )

    err = refusal(given) || flunk("the client was built without its server variable")
    assert "server_var_required" == err.code, err.msg
    assert String.contains?(err.msg, "the server variable 'zzvar' is required"), err.msg
    refute String.contains?(err.msg, canary), err.msg
    assert String.contains?(err.msg, "https://user:[redacted]@api.example.test/bot{zzvar}"), err.msg
  end

  # A server the caller names gives the base its URL, filled from its own
  # variables beneath the caller's, and only those; a name the API does not
  # declare is refused.
  test "a server named by the caller" do
    found = S.getprop(ProjectName.Config.shared_config(), "servers")
    servers = if S.islist(found), do: for(i <- 0..(S.size(found) - 1)//1, do: S.getelem(found, i)), else: []

    named =
      Enum.count(servers, fn sv ->
        name = S.getprop(sv, "name")

        if is_binary(name) do
          own = S.getprop(sv, "variables")

          client =
            ProjectName.new(
              Omni.at_path(
                S.jm([
                  "test", S.jm(["active", true]),
                  "server", S.jm(["name", name, "variable", S.jm(["zzown", "Z1"])])
                ])
              )
            )

          resolved = Omni.at_home(ProjectName.options(client))
          vars = S.getpath(resolved, "server.variable")
          assert "Z1" == S.getprop(vars, "zzown"), "server #{name}: the caller's variable"

          for key <- S.keysof(vars), key != "zzown" do
            assert S.getprop(own, key) == S.getprop(vars, key), "server #{name}: its own #{key}"
          end

          count = if S.ismap(own), do: S.size(own), else: 0
          assert count + 1 == S.size(vars), "server #{name}: only its own variables"
          assert filled(S.getprop(sv, "url"), vars) == S.getprop(resolved, "base"), "server #{name}: the base"
          true
        else
          false
        end
      end)

    err = refusal(Omni.at_path(S.jm(["test", S.jm(["active", true]), "server", S.jm(["name", "zznone"])])))
    assert err != nil and "server_unknown" == err.code, inspect(err)
    IO.puts("server variable: #{named} named server(s) gave the base and only their own variables")
  end

  # test.active puts a client in test mode as ProjectName.test/2 does: the test
  # feature on, so the mock answers, unless the caller switched it off itself.
  test "test.active switches test mode on" do
    client = ProjectName.new(Omni.at_path(S.jm(["test", S.jm(["active", true])])))
    root = ProjectName.get_root_ctx(client)
    assert true == O.option(root, O.derived("testmode"))

    if nil != S.getpath(ProjectName.Config.shared_config(), "feature.test") do
      assert "test" == ProjectName.mode(client)
      assert true == O.feature_option(root, "test", "active")

      off =
        ProjectName.new(
          Omni.at_path(
            S.jm(["test", S.jm(["active", true]), "feature", S.jm(["test", S.jm(["active", false])])])
          )
        )

      offroot = ProjectName.get_root_ctx(off)
      assert true == O.option(offroot, O.derived("testmode"))
      assert false == O.feature_option(offroot, "test", "active")
    end
  end

  # A list a caller passes replaces the option's default whole, and one left
  # unset holds the default.
  test "a list option replaces its default" do
    client =
      ProjectName.new(
        Omni.at_path(
          S.jm([
            "base", @keyless_base,
            "auth", Omni.auth_off(),
            "allow", S.jm(["method", S.jt(["GET"])]),
            "clean", S.jm(["values", S.jt(["zzvalue-q1w2e3"])])
          ])
        )
      )

    root = ProjectName.get_root_ctx(client)
    held = fn id -> O.option(root, O.entry(id)) end
    assert ["GET"] == listed(held.("allow.method"))
    set = O.option(root, O.derived("allowmethod"))
    assert O.allows?(set, "get")
    refute O.allows?(set, "POST")
    assert ["zzvalue-q1w2e3"] == listed(held.("clean.values"))
    assert O.entry("clean.keys")["default"] == listed(held.("clean.keys"))
    refute String.contains?(ProjectName.Utility.clean(root, "zzvalue-q1w2e3"), "zzvalue-q1w2e3")
  end

  # Each map an option with a default sits in: an empty one is filled, and a
  # value of another kind is refused, never replaced by the defaults. So is one
  # in place of the feature map that test mode switches the mock on in.
  test "a value given where an option takes a map is refused" do
    typed = Enum.filter(O.entries(), &(&1["active"] == true and Map.has_key?(&1, "default")))

    maps =
      typed
      |> Enum.flat_map(fn entry ->
        keys = String.split(entry["path"], ".")
        for n <- 1..(length(keys) - 1)//1, do: Enum.join(Enum.take(keys, n), ".")
      end)
      |> Enum.uniq()
      |> Enum.sort()

    assert [] != maps, "this SDK's table has no option with a default inside a map"

    for path <- maps do
      given = S.jm([])
      S.setpath(given, Omni.path_of("base"), @keyless_base)
      S.setpath(given, path, S.jm([]))
      S.setpath(given, Omni.path_of("auth.active"), false)
      held = ProjectName.options(ProjectName.new(given))

      for entry <- typed, String.starts_with?(entry["path"], path <> ".") do
        got = S.getpath(held, entry["path"])
        assert entry["default"] == if(S.islist(got), do: listed(got), else: got), entry["path"]
      end
    end

    cases =
      (for path <- maps, value <- [123, "x"], do: {path, value, false}) ++
        for path <- [O.path("feature"), Omni.path_of("feature.test")], do: {path, 5, true}

    for {path, value, testmode} <- cases do
      given = S.jm([])
      S.setpath(given, path, value)
      if testmode, do: S.setpath(given, O.path("test.active"), true)
      err = assert_raise ProjectName.Error, fn -> ProjectName.new(given) end
      assert "options_invalid" == err.code, "#{path}: #{Exception.message(err)}"
    end

    IO.puts("construction: refused #{length(cases)} value(s) given where a map is expected")
  end

  # With auth switched off a client is built without a credential even where
  # the project requires one, and its requests carry none.
  test "auth.active false builds a client that sends no credential" do
    {:ok, sent} = Agent.start_link(fn -> [] end)
    opts = keyless_opts(sent)
    S.setprop(opts, "auth", Omni.auth_off())
    client = ProjectName.new(Omni.at_path(Omni.bound(opts, key: "OFFKEY-z9x8", pass: "OFFPASS-z9x8")))
    res = ProjectName.direct(client, S.jm(["path", "/off", "method", "GET"]))
    assert true == S.getprop(res, "ok"), "the request failed: " <> inspect(S.getprop(res, "err"))
    requests = Agent.get(sent, & &1)
    assert 1 == length(requests), "one request"

    for req <- requests, secret <- ["OFFKEY-z9x8", "OFFPASS-z9x8"] do
      refute String.contains?(inspect(req), secret), secret <> " was sent: " <> inspect(req)
    end
  end

  # A server's URL with each {name} filled from these variables, test-<name> where unset.
  defp filled(url, vars) do
    Regex.replace(~r/\{([A-Za-z0-9_]+)\}/, url, fn _, name ->
      case S.getprop(vars, name) do
        v when is_binary(v) and v != "" -> v
        _ -> "test-" <> name
      end
    end)
  end

  defp refusal(given) do
    ProjectName.new(given)
    nil
  rescue
    err in ProjectName.Error -> err
  end

  # Each key the table moves, retires or finds unused, in slot order, each path
  # once: an unused credential's own path and each former path no active option
  # lists, with the reason of the first entry to list it.
  defp refused_keys do
    O.entries()
    |> Enum.flat_map(fn entry ->
      moved =
        for was <- (entry["active"] == true && entry["was"]) || [],
            do: {was, "option_moved", "the #{was} option has moved: set #{moved_to(was)} instead"}

      retired =
        case entry["retired"] do
          nil -> []
          reason -> [{entry["path"], "option_retired", "the #{entry["path"]} option is retired: #{reason}"}]
        end

      unused =
        case entry["unused"] do
          nil ->
            []

          reason ->
            for at <- [entry["path"] | entry["was"] || []], moved_to(at) == "",
                do: {at, "option_unused", "the #{at} option is not used: #{reason}"}
        end

      moved ++ retired ++ unused
    end)
    |> Enum.uniq_by(&elem(&1, 0))
  end

  # Where an option set at a former path is set now: each option that names it.
  defp moved_to(at) do
    O.entries()
    |> Enum.filter(&(&1["active"] == true and at in (&1["was"] || [])))
    |> Enum.map(& &1["path"])
    |> Enum.sort()
    |> Enum.join(" or ")
  end

  defp refused_with(given, code, said) do
    err = refusal(given) || flunk("no #{code} error: #{said}")
    assert code == err.code, err.msg
    assert String.contains?(err.msg, said), err.msg
  end

  # The value a caller passed in an option's earlier form: a comma string for
  # a list, a numeric string for an integer, else a value of the kind it was.
  defp former_value(entry, from) do
    case from do
      "null" -> nil
      "number" -> 20
      "boolean" -> true
      "list" -> S.jt(["x"])
      "map" -> S.jm(["tenant", "x"])
      _ -> if(is_list(entry["default"]), do: "a,b", else: if(is_number(entry["default"]), do: "4", else: "x"))
    end
  end

  defp refused(credential) do
    {:ok, sent} = Agent.start_link(fn -> [] end)
    err = assert_raise ProjectName.Error, fn -> ProjectName.new(Omni.at_path(keyless_opts(sent))) end
    assert "auth_required" == err.code, err.msg

    for name <- credential ++ ["set " <> Omni.path_of("auth.active") <> " to false"] do
      assert String.contains?(err.msg, name), err.msg
    end

    assert [] == Agent.get(sent, & &1), "a refused client sent a request"
    IO.puts("keyless: refused without " <> Enum.join(credential, ", "))
  end

  defp sends(auth) do
    {:ok, sent} = Agent.start_link(fn -> [] end)
    client = ProjectName.new(Omni.at_path(keyless_opts(sent)))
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
