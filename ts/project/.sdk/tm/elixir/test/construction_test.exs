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
    required = first_required()

    placing =
      case first_set() do
        nil -> [map_or(S.getprop(options, "auth"), S.jm([]))]
        set -> for s <- Omni.schemes_of(set), S.getprop(s, "kind") != "hmac", do: map_or(S.getprop(s, "auth"), S.jm([]))
      end

    configured = Omni.credentialed?(options)

    cond do
      first_signs?() ->
        IO.puts("keyless: skipped, the first scheme signs, which the hmac feature does")

      why = resolved() ->
        IO.puts(why)

      configured ->
        IO.puts("keyless: skipped, this SDK's config sets a credential")

      [] != required ->
        refused(required)

      true ->
        sends(placing)
    end
  end

  # The active feature that resolves the credential, in these options.
  defp resolver(options) do
    Enum.find(["secrets", "station"], &(true == O.walk(options, Omni.path_of("feature." <> &1 <> ".active"))))
  end

  # Why a config that starts such a feature leaves the keyless tests nothing to prove.
  defp resolved do
    client = ProjectName.new(Omni.at_path(S.jm(["base", @keyless_base, "auth", Omni.auth_off()])))
    name = resolver(ProjectName.options(client))
    name && "keyless: skipped, the #{name} feature resolves the credential"
  end

  test "an active station resolves the credential" do
    station = fn active -> Omni.at_path(S.jm(["feature", S.jm(["station", S.jm(["active", active])])])) end
    assert "station" == resolver(station.(true))
    assert nil == resolver(station.(false))
  end

  # What an unauthorized answer says where the first set lacks these options, and
  # the feature that would place a credential for one of its schemes.
  defp unset(names) do
    many = length(names) > 1
    named = if many, do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names), else: Enum.join(names)

    feature =
      Omni.schemes_of(first_set())
      |> Enum.filter(fn scheme -> Enum.any?(Omni.slot_ids(scheme), &(O.path(&1) in names)) end)
      |> Enum.find_value(&S.getprop(&1, "feature"))

    needs =
      if is_binary(feature),
        do: if(many, do: ", and", else: " and") <> " the " <> feature <> " feature is not active",
        else: ""

    ": the " <> named <> if(many, do: " options are", else: " option is") <> " not set" <> needs
  end

  # The keyless client's request answered 401, through the steps an operation
  # takes from its point to its response: the error names the options the
  # scheme takes that the client has not set, and only those. With auth
  # switched off it says that, and with a credential it reads as it always has.
  test "keyless 401" do
    options = Omni.at_home(map_or(S.getprop(ProjectName.Config.shared_config(), "options"), S.jm([])))
    credential = first_required()
    needs = first_needs()
    configured = Omni.credentialed?(options)
    answer = fn extra -> answer401(options_of(extra)).said end

    bare = "request: 401: Unauthorized"
    named = Enum.join(needs, " and ")

    cond do
      first_signs?() ->
        IO.puts("keyless: skipped, the first scheme signs, which the hmac feature does")

      why = resolved() ->
        IO.puts(why)

      configured ->
        IO.puts("keyless: skipped, this SDK's config sets a credential")

      true ->
        if [] == credential do
          assert answer.([]) == if([] == needs, do: bare, else: bare <> unset(needs))

          IO.puts("keyless: 401 names " <> if([] == needs, do: "no option", else: named))

          if length(needs) > 1 do
            others = tl(needs)
            assert bare <> unset([hd(needs)]) == answer.(for(path <- others, do: {Omni.home_of(path), "k1"}))
            IO.puts("keyless: 401 with " <> Enum.join(others, " and ") <> " set names " <> hd(needs))
          end
        end

        if [] != needs do
          assert bare <> ": auth is switched off for this client" == answer.([{"auth", Omni.auth_off()}])
          IO.puts("keyless: 401 with auth off says so")
        end

        keyed = answer.(first_keys("k1"))
        assert bare == keyed
        IO.puts("keyless: 401 with a credential reads " <> keyed)

        # What the caller sets under the scheme's name goes out where the client
        # places no credential and gives way to the one it places, once either
        # way, and the refusal names no option. A set of several schemes has no
        # one name.
        schemes = Omni.schemes_of(first_set())
        scheme = List.first(schemes) || S.jm(["auth", S.getprop(options, "auth")])

        cond do
          [] != credential ->
            nil

          length(schemes) > 1 or ([] == needs and S.getpath(scheme, "auth.name") == nil) ->
            IO.puts("keyless: 401 with the caller's own credential: none, the first set has no one name")

          true ->
            states = [{"no key", [], false}, {"auth off", [{"auth", Omni.auth_off()}], false}, {"a key", first_keys("k1"), true}]

            gave =
              for way <- Omni.ways(scheme, "OWN01"), {state, extra, gives} <- states do
                got = answer401(options_of([way | extra]), scheme)
                label = "#{Omni.shown_way(way)} with #{state}: #{inspect(got.wire)}"
                assert if(gives, do: carries_one?(got.wire, scheme, "OWN01"), else: carried(got.wire, scheme) == "OWN01"), label
                assert bare == got.said, label
                gives
              end

            replaced = Enum.count(gave, & &1)

            IO.puts("keyless: 401 with the caller's own #{Omni.where_of(scheme)}: sent #{length(gave) - replaced}, " <>
                      "replaced #{replaced}, bare #{length(gave)}")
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

    # A project may start cache for every client, which would answer the repeats.
    client =
      ProjectName.new(
        Omni.at_path(
          S.jm(["base", @keyless_base, "auth", Omni.auth_off(), "headers", S.jm(["x-probe-a", "1"]),
                "feature", S.jm(["cache", S.jm(["active", false])]),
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

  # Each option the model moved, retired or finds unused: set where it was, or
  # set at all, construction is refused, naming where it is set now or why it is
  # not used.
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

    IO.puts("options: refused #{moved} moved, #{retired} retired, #{length(unused)} unused")
    assert moved > 0 and retired > 0
  end

  defp active_path(name), do: Omni.path_of("feature." <> name <> ".active")

  # Options for a live client that turns each of these features on.
  defp turning_on(names, testmode \\ false) do
    opts = Omni.as_given(S.jm(["base", "https://required.example.test", "auth", Omni.auth_off()]))
    Enum.each(names, &S.setpath(opts, active_path(&1), true))
    if testmode, do: S.setpath(opts, Omni.path_of("test.active"), true)
    opts
  end

  defp turning_off(name) do
    opts = turning_on([])
    S.setpath(opts, active_path(name), false)
    opts
  end

  # The config as a model that turns the feature on leaves it.
  defp switched_on(name) do
    config = ProjectName.Config.make_config()
    path = active_path(name)
    inside = Omni.path_of("feature") <> "." <> name <> "."

    at =
      if String.starts_with?(path, inside),
        do: "feature." <> name <> ".options." <> String.replace_prefix(path, inside, ""),
        else: "options." <> path

    S.setpath(config, at, true)
    config
  end

  # The options a client makes of these, each at its path, under a config, or
  # the refusal.
  defp made_under(options, config) do
    ctx = ProjectName.Context.new(S.jm(["opname", "load", "ctrl", S.jm([])]), ProjectName.get_root_ctx(ProjectName.test()))
    S.setprop(ctx, "options", options)
    S.setprop(ctx, "config", config)
    {:ok, ProjectName.Utility.make_options(ctx)}
  rescue
    err in ProjectName.Error -> {:error, err}
  end

  # A client outside test mode has to set a required option, and one of a
  # feature's only where it turns the feature on, however it does.
  test "a required option" do
    required = Enum.filter(O.entries(), &(&1["required"] == true))

    if required == [] do
      IO.puts("required: skipped, this SDK requires no option")
    else
      config = &ProjectName.Config.make_config/0
      names = required |> Enum.map(& &1["feature"]) |> Enum.reject(&(&1 in [nil, "test"])) |> Enum.uniq()

      # A test client is refused for none, and shows which start with no value.
      assert {:ok, held} = made_under(turning_on(names, true), config.())
      assert {:ok, starts} = made_under(turning_on([], true), config.())
      unset = Enum.filter(required, &(O.walk(held, &1["path"]) in [nil, ""]))
      own = Enum.filter(names, &(true == O.walk(starts, active_path(&1))))

      judge = fn options, config, on ->
        want = Enum.find(unset, &(&1["feature"] == nil or &1["feature"] in on))

        case {made_under(options, config), want} do
          {{:ok, _}, nil} ->
            :created

          {{:ok, _}, entry} ->
            flunk("a client without #{entry["path"]} was created")

          {{:error, err}, nil} ->
            flunk("a client that needs no required option: #{err.msg}")

          {{:error, err}, entry} ->
            assert "option_required" == err.code, err.msg
            assert String.ends_with?(err.msg, ": the #{entry["path"]} option is required"), err.msg
            :refused
        end
      end

      judged =
        Enum.flat_map(names, fn name ->
          others = List.delete(own, name)
          on = [name | others]

          listed =
            if active_path(name) == Omni.path_of("feature") <> "." <> name <> ".active" do
              opts = turning_on([])
              S.setpath(opts, Omni.path_of("feature"), S.jt([S.jm(["name", name, "active", true])]))
              [judge.(opts, config.(), on)]
            else
              []
            end

          [
            judge.(turning_on([name]), config.(), on),
            judge.(turning_on([]), switched_on(name), on),
            judge.(turning_off(name), config.(), others),
            judge.(turning_off(name), switched_on(name), others)
          ] ++ listed
        end)

      seen = [judge.(turning_on([]), config.(), own) | judged]

      IO.puts(
        "required: refused #{Enum.count(seen, &(&1 == :refused))} client(s), " <>
          "created #{Enum.count(seen, &(&1 == :created))} with its feature off"
      )
    end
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

  # A feature that starts has the settings the model gives it, whether its
  # switch alone is given or the model starts it, and wherever this SDK sets
  # the switch.
  test "a feature that starts has the model's settings" do
    config = &ProjectName.Config.make_config/0
    plain = &Omni.toomni(&1, false)
    features = S.getprop(config.(), "feature")
    names = S.keysof(features)

    held =
      for on <- [[] | Enum.map(names, &[&1])], reduce: 0 do
        count ->
          options = Omni.filled(turning_on(on))
          assert {:ok, made} = made_under(options, config.())

          paths =
            for name <- names,
                true == O.walk(made, active_path(name)),
                own = S.getprop(S.getprop(features, name), "options"),
                key <- S.keysof(own),
                key != "active",
                path = Enum.join([Omni.path_of("feature"), name, key], "."),
                O.walk(options, path) == nil do
              assert plain.(S.getprop(own, key)) == plain.(O.walk(made, path)), path
              path
            end

          count + length(paths)
      end

    IO.puts("features: a client held #{held} setting(s) of the model")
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
      held = ProjectName.options(ProjectName.new(Omni.filled(given)))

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
    {fetcher, sent} = answering(200, "OK")
    opts = keyless_opts(fetcher)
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

  # ---- sets of schemes --------------------------------------------------------

  defp set_skip(why), do: IO.puts("SKIP construction sets: " <> why)

  defp set_signs?(set), do: Enum.any?(Omni.schemes_of(set), &(S.getprop(&1, "kind") == "hmac"))

  defp has_feature?(name), do: S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), name) != nil

  defp set_credential(set), do: listed(S.getprop(set, "credential")) || []

  # A value at each option a set's schemes read, and the signer on where the
  # set signs and this SDK carries it.
  defp keys_of(set) do
    keys = S.jm([])
    Enum.each(Omni.set_ids(set), &S.setpath(keys, Omni.id_home(&1), "v1"))
    if set_signs?(set) and has_feature?("hmac"), do: S.setpath(keys, Omni.home_of(Omni.path_of("feature.hmac.active")), true)
    keys
  end

  # The options with the secrets and station features off, where this SDK carries
  # them: a model that switches one on exempts every client from the refusal.
  defp quietly(options) do
    for name <- ["secrets", "station"], has_feature?(name),
      do: S.setpath(options, Omni.home_of(Omni.path_of("feature." <> name <> ".active")), false)

    options
  end

  # Whether a client of a set can be built outside test mode.
  defp buildable?(set), do: not set_signs?(set) or has_feature?("hmac") or set_credential(set) == []

  defp with_scheme(options, name) do
    out = if S.ismap(options), do: S.clone(options), else: S.jm([])
    S.setpath(out, Omni.id_home("auth.scheme"), name)
    out
  end

  # A client of this SDK's own config built of these options. A base of its
  # own leaves the set to the caller and the values.
  defp set_client(options) do
    given = if S.ismap(options), do: S.clone(options), else: S.jm([])
    if not O.present?(given, Omni.id_home("base")), do: S.setpath(given, Omni.id_home("base"), @keyless_base)
    ProjectName.new(Omni.at_path(given))
  end

  # The set a client of these options chose.
  defp chose(options), do: O.walk(Omni.at_home(ProjectName.options(set_client(options))), Omni.id_home("auth.scheme"))

  defp refused_by(options, code, words \\ []) do
    err =
      try do
        set_client(options)
        nil
      rescue
        err in ProjectName.Error -> err
      end

    assert err != nil, "expected a #{code} error"
    assert code == err.code, err.msg

    for word <- words do
      assert String.contains?(err.msg, word), word <> ": " <> err.msg
    end
  end

  # Every scheme of every set, once, by name.
  defp set_schemes do
    Omni.sets() |> Enum.flat_map(&Omni.schemes_of/1) |> Enum.uniq_by(&S.getprop(&1, "name"))
  end

  defp kinds_count(schemes, kind), do: Enum.count(schemes, &(S.getprop(&1, "kind") == kind))

  defp scheme_named?(schemes, name), do: Enum.any?(schemes, &(S.getprop(&1, "name") == name))

  # A set is named by its schemes' declared names joined by +, in any order; a
  # set of one scheme by that name, or by a kind no other scheme has. A name no
  # set sends alone, an unknown name and a shared kind are refused, listing the sets.
  test "construction sets: auth.scheme names a set" do
    named = Enum.filter(Omni.sets(), &(S.getprop(&1, "name") != "" and buildable?(&1)))

    if named == [] do
      set_skip("this SDK declares no named set")
    else
      schemes = set_schemes()

      bykind =
        Enum.count(named, fn set ->
          names = Enum.map(Omni.schemes_of(set), &S.getprop(&1, "name"))

          for name <- [S.getprop(set, "name"), names |> Enum.reverse() |> Enum.join("+")] do
            assert S.getprop(set, "name") == chose(with_scheme(keys_of(set), name)), name
          end

          kind = S.getprop(hd(Omni.schemes_of(set)), "kind")

          if length(names) == 1 and kinds_count(schemes, kind) == 1 and not scheme_named?(schemes, kind) do
            assert S.getprop(set, "name") == chose(with_scheme(keys_of(set), kind)), kind
            true
          else
            false
          end
        end)

      setnames = Enum.map_join(Omni.sets(), ", ", &S.getprop(&1, "name"))
      refused_by(with_scheme(S.jm([]), "zznoset"), "scheme_unknown", ["'zznoset'", setnames])

      alone = for set <- Omni.sets(), [one] <- [Omni.schemes_of(set)], do: S.getprop(one, "name")
      inner = Enum.find(schemes, &(S.getprop(&1, "name") not in alone))

      if inner != nil do
        name = S.getprop(inner, "name")
        holder = Enum.find(Omni.sets(), &scheme_named?(Omni.schemes_of(&1), name))
        refused_by(with_scheme(S.jm([]), name), "scheme_unknown", ["'" <> name <> "'", S.getprop(holder, "name")])
      end

      shared =
        schemes
        |> Enum.map(&S.getprop(&1, "kind"))
        |> Enum.find(&(kinds_count(schemes, &1) > 1 and not scheme_named?(schemes, &1)))

      if shared != nil, do: refused_by(with_scheme(S.jm([]), shared), "scheme_ambiguous", ["'" <> shared <> "'"])

      refused = 1 + if(inner == nil, do: 0, else: 1) + if(shared == nil, do: 0, else: 1)
      IO.puts("sets: named #{length(named)} set(s), #{bykind} by kind, refused #{refused} name(s)")
    end
  end

  # With none named, the server in use names the set; else the first set whose
  # every option has a value; else the first, sent with what it has.
  test "construction sets: with no set named, the first whose every option has a value" do
    sets = Omni.sets()
    usable = Enum.filter(sets, &buildable?/1)

    if length(sets) < 2 or length(usable) < 2 do
      set_skip("this SDK declares one set")
    else
      met =
        Enum.count(usable, fn set ->
          given = Omni.set_ids(set)
          expected = Enum.find(sets, fn s -> Enum.all?(Omni.set_ids(s), &(&1 in given)) end)
          assert S.getprop(expected, "name") == chose(keys_of(set)), S.getprop(set, "name")
          S.getprop(expected, "name") == S.getprop(set, "name")
        end)

      testmode = S.jm([])
      S.setpath(testmode, Omni.id_home("test.active"), true)
      assert S.getprop(hd(sets), "name") == chose(testmode)

      found = S.getprop(ProjectName.Config.shared_config(), "servers")
      servers = if S.islist(found), do: for(i <- 0..(S.size(found) - 1)//1, do: S.getelem(found, i)), else: []

      byserver =
        Enum.count(servers, fn server ->
          set = Enum.find(sets, &(is_binary(S.getprop(server, "set")) and S.getprop(&1, "name") == S.getprop(server, "set")))

          if set != nil and buildable?(set) do
            opts = keys_of(set)
            S.setpath(opts, Omni.id_home("server.name"), S.getprop(server, "name"))
            assert S.getprop(set, "name") == chose(opts)
            true
          else
            false
          end
        end)

      IO.puts("sets: chose #{met} of #{length(usable)} set(s) by their values, #{byserver} by the server")
    end
  end

  # Where the project requires its credential, a client no set of which it can
  # send is refused, naming every set that needs one, sets by or and options by
  # and; a set the caller names is refused without its own options, by path.
  test "construction sets: refuses a client that can send no set, naming each" do
    sets = Omni.sets()
    required = Enum.filter(sets, &(set_credential(&1) != []))

    if required == [] or set_credential(hd(sets)) == [] do
      set_skip("this SDK's project requires no credential of its first set")
    else
      words =
        if length(required) > 1 do
          "set " <>
            Enum.map_join(required, ", or ", fn set ->
              Enum.map_join(set_credential(set), " and ", &("`" <> O.path(&1) <> "`"))
            end)
        else
          "set the " <> Enum.join(id_paths(S.getprop(hd(sets), "credential")), " and ") <> " option"
        end

      refused_by(quietly(S.jm([])), "auth_required", [words, "set " <> Omni.path_of("auth.active") <> " to false"])

      bynames =
        Enum.count(required, fn set ->
          if S.getprop(set, "name") != "" and buildable?(set) do
            own = "set the " <> Enum.join(id_paths(S.getprop(set, "credential")), " and ") <> " option"
            refused_by(with_scheme(quietly(S.jm([])), S.getprop(set, "name")), "auth_required", [own])
            chose(with_scheme(quietly(keys_of(set)), S.getprop(set, "name")))
            true
          else
            false
          end
        end)

      IO.puts("sets: refused naming #{length(required)} set(s), and #{bynames} named set(s) without their own options")
    end
  end

  # auth.name and auth.prefix place the credential of a set of one scheme; a
  # set of several places each where the API declares it, and refuses either.
  test "construction sets: a set of several schemes takes no auth.name or auth.prefix" do
    several = Enum.filter(Omni.sets(), &(length(Omni.schemes_of(&1)) > 1 and buildable?(&1)))

    if several == [] do
      set_skip("every set of this SDK holds one scheme")
    else
      for set <- several, key <- ["name", "prefix"] do
        opts = with_scheme(keys_of(set), S.getprop(set, "name"))
        S.setpath(opts, Omni.id_home("auth." <> key), "zz")
        refused_by(opts, "set_placement", ["'" <> S.getprop(set, "name") <> "'", Omni.path_of("auth." <> key)])
      end

      IO.puts("sets: refused auth.name and auth.prefix for #{length(several)} set(s) of several schemes")
    end
  end

  # Options of these values, each at its path.
  defp options_of(entries) do
    out = S.jm([])
    for {at, value} <- entries, do: S.setpath(out, at, value)
    out
  end

  # A key for the first set, which may need no option.
  defp first_keys(value) do
    case {first_needs(), O.slot_id(first_scheme())} do
      {[], id} when id != nil -> [{Omni.id_home(id), value}]
      {needs, _id} -> for path <- needs, do: {Omni.home_of(path), value}
    end
  end

  defp client_of(options, fetcher) do
    given = if S.ismap(options), do: S.clone(options), else: S.jm([])
    S.setpath(given, Omni.id_home("base"), @keyless_base)
    S.setprop(given, "utility", S.jm(["fetcher", fetcher]))
    ProjectName.new(Omni.at_path(given))
  end

  # One direct call of a client of these options, given parts of its own.
  defp directly(options, call \\ []) do
    {fetcher, sent} = answering(200, "OK")
    client = client_of(options, fetcher)
    args = S.jm(["path", "/probe", "method", "GET"])
    for {key, value} <- call, do: S.setprop(args, key, value)
    res = ProjectName.direct(client, args)
    assert true == S.getprop(res, "ok"), "the request failed: " <> inspect(S.getprop(res, "err"))
    assert 1 == length(Agent.get(sent, & &1)), "one request"
    %{client: client, wire: last(sent)}
  end

  # A request the server refuses as unauthorized, for a client of these options:
  # the message, and what it carried. Its operation declares the scheme's name
  # as an argument, which the call's fields give or not.
  defp answer401(options, scheme \\ nil, match \\ []),
    do: refused_call(options, scheme, ["reqmatch", S.jm(match)])

  defp refused_call(options, scheme, fields) do
    {fetcher, sent} = answering(401, "Unauthorized")
    client = client_of(options, fetcher)
    utility = ProjectName.get_utility(client)
    args = S.jm(["params", S.jt([])])

    if scheme != nil do
      {where, name} = {Omni.where_of(scheme), Omni.sent_as(scheme)}
      S.setprop(args, where, S.jt([S.jm(["name", name, "orig", name, "kind", where])]))
    end

    point = S.jm(["parts", S.jt([]), "args", args, "params", S.jt([]), "alias", S.jm([]), "transform", S.jm([])])
    given = S.jm(["opname", "list", "point", point | fields])
    ctx = S.getprop(utility, "make_context").(given, ProjectName.get_root_ctx(client))

    for step <- ["make_spec", "make_request", "make_response"] do
      {_, err} = S.getprop(utility, step).(ctx)
      if err != nil, do: raise(err)
    end

    result = S.getprop(ctx, "result")
    err = S.getprop(result, "err")
    assert "request_status" == if(is_struct(err, ProjectName.Error), do: err.code), inspect(err)
    assert 401 == S.getprop(result, "status")
    %{client: client, wire: last(sent), said: err.msg}
  end

  # What one request carries under a scheme, where that scheme places it.
  defp carried(wire, scheme), do: Omni.found_at(wire.url, wire.headers, scheme)

  # Whether a request carries one credential under a scheme, and nowhere this value.
  defp carries_one?(wire, scheme, but \\ nil) do
    value = carried(wire, scheme)

    value not in [nil, ""] and not String.contains?(value, ", ") and
      (but == nil or not String.contains?(inspect(wire), but))
  end

  # A value that went out as a credential is one the cleaned copies mask.
  defp registered?(got, value) do
    cleaned = ProjectName.Utility.clean(ProjectName.get_root_ctx(got.client), value)
    not String.contains?(cleaned, value)
  end

  defp formed(scheme, value) do
    prefix = S.getpath(scheme, "auth.prefix")

    if "header" == Omni.where_of(scheme) and is_binary(prefix) and prefix != "",
      do: prefix <> " " <> value,
      else: value
  end

  # Whether each scheme of a set places a credential.
  defp places_each?(set), do: Enum.all?(Omni.schemes_of(set), &(S.getprop(&1, "kind") in ["apikey", "bearer", "basic"]))

  # The schemes of a set whose credential goes out, each with its index: of
  # those that send under one name in one place, the last.
  defp sending(schemes) do
    schemes
    |> Enum.with_index()
    |> Enum.reject(fn {scheme, i} -> Omni.shares_name?([scheme], Enum.drop(schemes, i + 1)) end)
  end

  # Whether another scheme of a set sends under the name of the one at this index.
  defp shared?(schemes, at), do: Omni.shares_name?([Enum.at(schemes, at)], List.delete_at(schemes, at))

  # With no feature placing it, each scheme of a set of several sends its own
  # options where the API declares it, whether the set is named or chosen by
  # its values. Of schemes that share a place the last one's credential is there.
  test "construction sets: a set of several schemes places each credential where its scheme declares it" do
    several = Enum.filter(Omni.sets(), &(length(Omni.schemes_of(&1)) > 1 and places_each?(&1)))

    if several == [] do
      set_skip("this SDK declares no set of several schemes that each place a credential")
    else
      count =
        Enum.reduce(several, 0, fn set, count ->
          schemes = Omni.schemes_of(set)
          own = for {_, i} <- Enum.with_index(schemes), do: {"ZZSET#{i}A", "ZZSET#{i}B"}
          keys = S.jm([])

          for {scheme, {key, pass}} <- Enum.zip(schemes, own), [first | rest] <- [Omni.slot_ids(scheme)] do
            S.setpath(keys, Omni.id_home(first), key)
            if "basic" == S.getprop(scheme, "kind") and rest != [], do: S.setpath(keys, Omni.id_home(hd(rest)), pass)
          end

          ways = [with_scheme(keys, S.getprop(set, "name"))]
          ways = if S.getprop(set, "name") == chose(keys), do: ways ++ [keys], else: ways

          Enum.reduce(ways, count, fn options, count ->
            wire = directly(quietly(options)).wire

            Enum.reduce(sending(schemes), count, fn {scheme, i}, count ->
              {key, pass} = Enum.at(own, i)
              value = if "basic" == S.getprop(scheme, "kind"), do: Base.encode64(key <> ":" <> pass), else: key

              assert formed(scheme, value) == carried(wire, scheme),
                     "#{S.getprop(set, "name")}: #{S.getprop(scheme, "name")}: #{inspect(wire)}"

              count + 1
            end)
          end)
        end)

      IO.puts("sets: placed #{count} credential(s) of #{length(several)} set(s) of several schemes, " <>
                "each where its scheme declares it")
    end
  end

  # auth.name moves the credential of a set of one scheme. What the caller sets
  # under either name goes out where the client places none, and is a value to
  # clean; both names give way to a credential the client places.
  test "what a caller sets under a renamed credential" do
    options = Omni.at_home(map_or(S.getprop(ProjectName.Config.shared_config(), "options"), S.jm([])))
    alone = length(Omni.schemes_of(first_set())) == 1 and not Omni.credentialed?(options)
    own = if alone, do: List.first(Omni.placers(first_set()))

    why =
      if own == nil,
        do: "renamed: skipped, the first set of this SDK places no one credential a client could rename",
        else: resolved()

    if why do
      IO.puts(why)
    else
      name = "X-App-Id"
      where = Omni.where_of(own)
      renamed = Omni.scheme_at(where, name)
      off = [{Omni.id_home("auth.active"), false}]
      without = if [] == first_required(), do: [off, []], else: [off]
      ways = for scheme <- [own, renamed], way <- Omni.ways(scheme, "RENAMED01"), do: {scheme, way}
      ask = fn {scheme, way}, more -> answer401(options_of([way, {Omni.id_home("auth.name"), name} | more]), scheme) end

      sent =
        for {scheme, way} = asked <- ways, more <- without do
          got = ask.(asked, more)
          label = "#{Omni.shown_way(way)}: #{inspect(got.wire)}"
          assert "RENAMED01" == carried(got.wire, scheme), label
          assert registered?(got, "RENAMED01"), label <> ": went out unregistered"
        end

      replaced =
        for {_scheme, way} = asked <- ways do
          wire = ask.(asked, first_keys("KEYED01")).wire
          assert carries_one?(wire, renamed, "RENAMED01"), "#{Omni.shown_way(way)} beside the credential: #{inspect(wire)}"
        end

      IO.puts("renamed: the caller's #{where} went out #{length(sent)} time(s) and gave way #{length(replaced)} time(s)")
    end
  end

  # A client's header replaces the default of the same name, so one goes out.
  test "a client's header replaces a default whatever its case" do
    options = Omni.at_home(map_or(S.getprop(ProjectName.Config.shared_config(), "options"), S.jm([])))

    for name <- S.keysof(S.getprop(options, "headers")), own <- Omni.spellings(name) do
      wire = directly(S.jm(["auth", Omni.auth_off(), "headers", S.jm([own, "CLIENT01"])])).wire
      assert ["CLIENT01"] == values_of(wire, name), "#{own}: #{inspect(wire)}"
    end
  end

  # What a call passes under a name, itself or as its operation's argument, goes
  # out in place of the client's and of the credential, and the call is not
  # changed. A query argument gives way to the credential, and is then no secret.
  test "what a call passes replaces the client's whatever a header's case" do
    off = [{"auth", Omni.auth_off()}]

    cases =
      for one <- Enum.take(Omni.placers(first_set()), 1),
          given <- [off] ++ if(length(Omni.schemes_of(first_set())) == 1, do: [first_keys("KEYED01")], else: []),
          do: {one, given}

    sent =
      for {{scheme, given}, i} <- Enum.with_index([{Omni.scheme_at("header", "x-probe-a"), off} | cases]),
          {call, j} <- Enum.with_index(passing(scheme, "CALL01")) do
        clients = Omni.ways(scheme, "CLIENT01")
        options = options_of([Enum.at(clients, rem(j, length(clients))) | given])
        passed = Omni.shown_way(call)
        got = directly(options, [call])
        label = "#{passed}: #{inspect(got.wire)}"
        assert "CALL01" == carried(got.wire, scheme), label
        assert passed == Omni.shown_way(call), label <> ": the call was changed"
        assert i == 0 or registered?(got, "CALL01"), label <> ": went out unregistered"
        argued = answer401(options, scheme, [Omni.sent_as(scheme), "CALL01"])
        yields = i == 2 and Omni.where_of(scheme) == "query"
        want = if yields, do: "KEYED01", else: "CALL01"
        assert want == carried(argued.wire, scheme), "an argument: " <> inspect(argued.wire)
        refute yields and registered?(argued, "CALL01"), "what gave way was registered"

        # Through a binary handle, what the entity's match holds is the call's own.
        held =
          refused_call(options, scheme, ["match", S.jm([Omni.sent_as(scheme), "HELD01"]),
            "ctrl", S.jm(["transfer", S.jm(["slot", "", "direction", "write"])])])

        want = if yields, do: "KEYED01", else: "HELD01"
        assert want == carried(held.wire, scheme), "a handle's argument: " <> inspect(held.wire)
        if yields, do: 1, else: 2
      end

    IO.puts("call: what a call passed went out #{Enum.sum(sent)} time(s)")
  end

  # The parts of a direct call that pass a value under a scheme's name.
  defp passing(scheme, value) do
    name = Omni.sent_as(scheme)

    if "query" == Omni.where_of(scheme),
      do: [{"query", S.jm([name, value])}, {"path", "/probe?" <> name <> "=" <> value}],
      else: Enum.reverse(Omni.ways(scheme, value))
  end

  # In a set of several, what the caller sets stands in for the one scheme it names
  # and goes out beside the credentials of the others. Under the first set's
  # name it gives way to another set, and goes out where that one sends nothing.
  test "construction sets: what a caller sets beside a set" do
    first = Omni.placers(first_set())
    raw = Enum.filter(Omni.sets(), &(set_credential(&1) == [] and places_each?(&1)))

    several =
      Enum.filter(raw, fn set ->
        schemes = Omni.schemes_of(set)
        length(schemes) > 1 and Enum.any?(0..(length(schemes) - 1), &(not shared?(schemes, &1)))
      end)

    others = Enum.reject(raw, &(first == [] or Omni.shares_name?(first, Omni.schemes_of(&1))))

    why = if several ++ others == [], do: "no set of this SDK leaves a name for the caller to set", else: resolved()

    if why do
      set_skip(why)
    else
      ask = fn set, scheme, {at, value}, keys ->
        options = with_scheme(keys, S.getprop(set, "name"))
        S.setpath(options, at, value)
        answer401(options, scheme)
      end

      beside =
        for set <- several,
            {scheme, at} <- Enum.with_index(Omni.schemes_of(set)),
            not shared?(Omni.schemes_of(set), at),
            way <- Omni.ways(scheme, "CALLER01") do
          rest = List.delete_at(Omni.schemes_of(set), at)
          ids = Enum.flat_map(rest, &Omni.slot_ids/1)
          got = ask.(set, scheme, way, options_of(Enum.map(ids, &{Omni.id_home(&1), "SETKEY01"})))
          label = "#{S.getprop(set, "name")}: #{Omni.shown_way(way)}: #{inspect(got.wire)}"
          assert "CALLER01" == carried(got.wire, scheme), label
          for theirs <- rest, do: assert(carries_one?(got.wire, theirs), label)
          assert "request: 401: Unauthorized" == got.said, label
        end

      without =
        for set <- others, scheme <- first, way <- Omni.ways(scheme, "CALLER01") do
          label = "#{Omni.shown_way(way)} beside #{S.getprop(set, "name")}: "
          wire = ask.(set, scheme, way, keys_of(set)).wire
          assert nil == carried(wire, scheme), label <> inspect(wire)
          wire = ask.(set, scheme, way, S.jm([])).wire
          assert "CALLER01" == carried(wire, scheme), label <> "no key: " <> inspect(wire)
        end

      IO.puts("sets: the caller's credential went out beside #{length(beside)} credential(s), gave way to " <>
                "#{length(without)} other set(s), and went out for #{length(without)} that sent none")
    end
  end

  # A set whose scheme needs a feature that is off, the signer or the secrets
  # feature that refreshes a token the caller does not hold, constructs where the
  # project does not require its credential, and an unauthorized answer names it.
  # What the caller sets under the scheme's name goes out in its place.
  test "construction sets: a 401 names the feature a set needs that is off" do
    needing =
      Enum.filter(Omni.sets(), fn set ->
        S.getprop(set, "name") != "" and Enum.any?(Omni.schemes_of(set), &is_binary(S.getprop(&1, "feature")))
      end)

    if needing == [] do
      set_skip("no set of this SDK needs a feature")
    else
      {answered, refused, stood} =
        Enum.reduce(needing, {0, 0, 0}, fn set, {answered, refused, stood} ->
          signs = set_signs?(set)
          options = S.jm([])
          if signs, do: Enum.each(Omni.set_ids(set), &S.setpath(options, Omni.id_home(&1), "v1"))

          for s <- Omni.schemes_of(set), [feature] <- [S.getprop(s, "feature")], is_binary(feature), has_feature?(feature) do
            S.setpath(options, Omni.home_of(Omni.path_of("feature." <> feature <> ".active")), false)
          end

          given = with_scheme(options, S.getprop(set, "name"))

          if set_credential(set) != [] do
            refused_by(given, if(signs, do: "hmac_inactive", else: "auth_required"))
            {answered, refused + 1, stood}
          else
            said = answer401(given).said

            for s <- Omni.schemes_of(set), [feature] <- [S.getprop(s, "feature")], is_binary(feature) do
              assert String.contains?(said, "the " <> feature <> " feature is not active"), said
            end

            lone =
              case Omni.schemes_of(set) do
                [one] -> [if(signs, do: Omni.scheme_at("header", S.getpath(one, "hmac.header")), else: one)]
                _ -> []
              end

            sent =
              for scheme <- lone, {at, value} <- Omni.ways(scheme, "CALLER01") do
                options = S.clone(given)
                S.setpath(options, at, value)
                got = answer401(options, scheme)
                label = "#{S.getprop(set, "name")}: #{inspect(got.wire)}"
                assert "request: 401: Unauthorized" == got.said, label
                assert "CALLER01" == carried(got.wire, scheme), label
              end

            {answered + 1, refused, stood + length(sent)}
          end
        end)

      IO.puts("features: #{answered} set(s) constructed with a feature off and a 401 named it, #{refused} refused, " <>
                "the caller's credential sent for one on #{stood} request(s)")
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
    {fetcher, sent} = answering(200, "OK")
    err = assert_raise ProjectName.Error, fn -> ProjectName.new(Omni.at_path(keyless_opts(fetcher))) end
    assert "auth_required" == err.code, err.msg

    for name <- credential ++ ["set " <> Omni.path_of("auth.active") <> " to false"] do
      assert String.contains?(err.msg, name), err.msg
    end

    assert [] == Agent.get(sent, & &1), "a refused client sent a request"
    IO.puts("keyless: refused without " <> Enum.join(credential, ", "))
  end

  defp sends(placing) do
    {fetcher, sent} = answering(200, "OK")
    client = ProjectName.new(Omni.at_path(keyless_opts(fetcher)))
    res = ProjectName.direct(client, S.jm(["path", "/keyless", "method", "GET"]))
    assert true == S.getprop(res, "ok"), "the request failed: " <> inspect(S.getprop(res, "err"))

    requests = Agent.get(sent, & &1)
    assert 1 == length(requests), "one request"
    [req] = requests

    seen = inspect(req)

    for auth <- placing do
      name = if is_binary(S.getprop(auth, "name")), do: S.getprop(auth, "name"), else: ""
      where = S.getprop(auth, "in")
      where = if is_binary(where) and where != "", do: where, else: "header"
      named = if "header" == where and name != "", do: [String.downcase(name)], else: []

      for header <- ["authorization", "cookie"] ++ named do
        assert [] == values_of(req, header), header <> " was sent: " <> seen
      end

      if "query" == where and name != "" do
        names = (URI.parse(req.url).query || "") |> URI.query_decoder() |> Enum.map(&elem(&1, 0))
        refute name in names, "the credential parameter was sent: " <> seen
      end
    end

    refute Enum.any?(req.headers, fn {_key, value} -> Regex.match?(~r/^(basic|bearer)\b/i, value) end),
           "a credential header was sent: " <> seen

    IO.puts("keyless: sent 1 request, no credential")
  end

  # The first set of schemes; nil where the API declares none.
  defp first_set, do: List.first(Omni.sets())

  defp first_scheme do
    schemes = S.getprop(ProjectName.Config.shared_config(), "schemes")
    if S.islist(schemes) and S.size(schemes) > 0, do: map_or(S.getelem(schemes, 0), S.jm([])), else: S.jm([])
  end

  # Where this SDK sets the options of these ids.
  defp id_paths(ids), do: Enum.map(listed(ids) || [], &O.path/1)

  # What the first set is refused without, by path.
  defp first_required do
    case first_set() do
      nil ->
        listed(S.getprop(first_scheme(), "credential")) ||
          listed(S.getprop(ProjectName.Config.shared_config(), "credential")) || []

      set ->
        id_paths(S.getprop(set, "credential"))
    end
  end

  # The options that set the first set, by path.
  defp first_needs do
    case first_set() do
      nil ->
        listed(S.getprop(first_scheme(), "needs")) ||
          listed(S.getprop(ProjectName.Config.shared_config(), "needs")) || []

      set ->
        id_paths(S.getprop(set, "option"))
    end
  end

  defp first_signs? do
    members =
      case first_set() do
        nil -> if S.size(first_scheme()) > 0, do: [first_scheme()], else: []
        set -> Omni.schemes_of(set)
      end

    Enum.any?(members, &(S.getprop(&1, "kind") == "hmac"))
  end

  defp keyless_opts(fetcher), do: S.jm(["base", @keyless_base, "utility", S.jm(["fetcher", fetcher])])

  # A transport giving each request this status, and what it was given: each
  # request's URL, and its headers as spelled.
  defp answering(status, said) do
    {:ok, sent} = Agent.start_link(fn -> [] end)

    fetcher = fn _ctx, url, fetchdef ->
      given = S.getprop(fetchdef, "headers")

      headers =
        Enum.map(S.keysof(given), fn key ->
          value = S.getprop(given, key)
          {key, if(is_binary(value), do: value, else: S.stringify(value))}
        end)

      Agent.update(sent, &(&1 ++ [%{url: to_string(url), headers: headers}]))

      {S.jm(["status", status, "statusText", said,
             "headers", S.jm(["content-type", "application/json"]), "body", "{}",
             "json", fn -> S.jm([]) end]), nil}
    end

    {fetcher, sent}
  end

  defp last(sent), do: List.last(Agent.get(sent, & &1))

  # The values a request carries under a header name, however it is spelled.
  defp values_of(wire, name) do
    for {key, value} <- wire.headers, String.downcase(key) == String.downcase(name), do: value
  end

  defp map_or(value, alt), do: if(S.ismap(value), do: value, else: alt)

  defp listed(value) do
    if S.islist(value),
      do: Enum.map(S.keysof(value), &S.getelem(value, String.to_integer(&1))),
      else: nil
  end
end
